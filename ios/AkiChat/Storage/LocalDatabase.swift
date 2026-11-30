import CoreData

protocol RecordDatabase: AnyObject {
    func load<T: Decodable>(_ key: String, as type: T.Type) throws -> T?
    func save<T: Encodable>(_ value: T, key: String) throws
    func loadConversations() throws -> [Conversation]?
    func saveConversations(_ conversations: [Conversation], dirtyIDs: Set<UUID>, deletedIDs: Set<UUID>) throws
}
extension RecordDatabase {
    func loadConversations() throws -> [Conversation]? {
        try load("conversations.v1", as: [Conversation].self)
    }
    func saveConversations(_ conversations: [Conversation], dirtyIDs: Set<UUID>, deletedIDs: Set<UUID>) throws {
        try save(conversations, key: "conversations.v1")
    }
}

/// Versioned Codable records in a Core Data SQLite store, with per-conversation sharding
/// to avoid re-encoding every conversation and attachment on each draft or stream checkpoint.
final class LocalDatabase: RecordDatabase {
    static let conversationsKey = "conversations.v1"
    static let conversationsIndexKey = "conversations.v1.index"
    static let conversationItemPrefix = "conversations.v1.item."
    private let container: NSPersistentContainer
    private let context: NSManagedObjectContext
    #if DEBUG
    private(set) var lastWrittenConversationShardCount = 0
    #endif
    init(url: URL? = nil, inMemory: Bool = false) throws {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "Record"; entity.managedObjectClassName = "NSManagedObject"
        let key = NSAttributeDescription(); key.name = "key"; key.attributeType = .stringAttributeType; key.isOptional = false
        let payload = NSAttributeDescription(); payload.name = "payload"; payload.attributeType = .binaryDataAttributeType; payload.isOptional = false
        entity.properties = [key, payload]; entity.uniquenessConstraints = [["key"]]
        model.entities = [entity]
        container = NSPersistentContainer(name: "AkiChat", managedObjectModel: model)
        let description = NSPersistentStoreDescription()
        if inMemory { description.type = NSInMemoryStoreType }
        else {
            let location = try url ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("AkiChat.sqlite")
            try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
            description.url = location; description.type = NSSQLiteStoreType
            description.setOption(FileProtectionType.completeUntilFirstUserAuthentication as NSObject, forKey: NSPersistentStoreFileProtectionKey)
        }
        description.shouldAddStoreAsynchronously = false
        container.persistentStoreDescriptions = [description]
        var failure: Error?
        container.loadPersistentStores { _, error in failure = error }
        if let failure = failure { throw failure }
        context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
    }
    private func fetchOne(_ key: String) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Record")
        request.predicate = NSPredicate(format: "key == %@", key); request.fetchLimit = 1
        return try context.fetch(request).first
    }
    private func upsert(_ key: String, data: Data) throws {
        let record = try fetchOne(key) ?? NSEntityDescription.insertNewObject(forEntityName: "Record", into: context)
        record.setValue(key, forKey: "key"); record.setValue(data, forKey: "payload")
    }
    private func deleteExact(_ key: String) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Record")
        request.predicate = NSPredicate(format: "key == %@", key)
        try context.fetch(request).forEach(context.delete)
    }
    private func deletePrefix(_ prefix: String) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Record")
        request.predicate = NSPredicate(format: "key BEGINSWITH %@", prefix)
        try context.fetch(request).forEach(context.delete)
    }
    private static func itemKey(_ id: UUID) -> String { conversationItemPrefix + id.uuidString }
    func loadConversations() throws -> [Conversation]? {
        var result: Result<[Conversation]?, Error>!
        context.performAndWait {
            defer { context.reset() }
            result = Result {
                if let indexRecord = try fetchOne(Self.conversationsIndexKey),
                   let indexData = indexRecord.value(forKey: "payload") as? Data {
                    let ids = try JSONDecoder().decode([UUID].self, from: indexData)
                    let decoder = JSONDecoder()
                    var loaded: [Conversation] = []
                    loaded.reserveCapacity(ids.count)
                    for id in ids {
                        guard let row = try fetchOne(Self.itemKey(id)),
                              let payload = row.value(forKey: "payload") as? Data else {
                            throw AppError.storage("会话数据不完整，请导出备份后重启。")
                        }
                        loaded.append(try decoder.decode(Conversation.self, from: payload))
                    }
                    return loaded
                }
                guard let legacy = try fetchOne(Self.conversationsKey),
                      let data = legacy.value(forKey: "payload") as? Data else { return nil }
                return try JSONDecoder().decode([Conversation].self, from: data)
            }
        }
        return try result.get()
    }
    func saveConversations(_ conversations: [Conversation], dirtyIDs: Set<UUID>, deletedIDs: Set<UUID>) throws {
        let orderedIDs = conversations.map(\.id)
        let currentSet = Set(orderedIDs)
        var failure: Error?
        var writtenShards = 0
        context.performAndWait {
            defer { context.reset() }
            do {
                let encoder = JSONEncoder()
                let existingIndexData = try fetchOne(Self.conversationsIndexKey)?.value(forKey: "payload") as? Data
                let existingIDs = try existingIndexData.map { try JSONDecoder().decode([UUID].self, from: $0) }
                let existingSet = Set(existingIDs ?? [])
                let targetIDs: Set<UUID>
                if existingIDs == nil {
                    targetIDs = currentSet
                } else if dirtyIDs.isEmpty && deletedIDs.isEmpty && existingIDs == orderedIDs {
                    targetIDs = []
                } else {
                    targetIDs = dirtyIDs.union(currentSet.subtracting(existingSet))
                }
                for conversation in conversations where targetIDs.contains(conversation.id) {
                    try upsert(Self.itemKey(conversation.id), data: try encoder.encode(conversation))
                    writtenShards += 1
                }
                let removed = deletedIDs.union(existingSet.subtracting(currentSet)).subtracting(currentSet)
                for id in removed { try deleteExact(Self.itemKey(id)) }
                let indexChanged = existingIDs == nil || existingIDs != orderedIDs
                if indexChanged {
                    try upsert(Self.conversationsIndexKey, data: try encoder.encode(orderedIDs))
                }
                if existingIDs == nil { try deleteExact(Self.conversationsKey) }
                if writtenShards > 0 || !removed.isEmpty || indexChanged {
                    try context.save()
                }
            } catch { context.rollback(); failure = error }
        }
        if let failure = failure { throw failure }
        #if DEBUG
        lastWrittenConversationShardCount = writtenShards
        #endif
    }
    func load<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        if key == Self.conversationsKey, type == [Conversation].self {
            guard let loaded = try loadConversations() else { return nil }
            return loaded as? T
        }
        var result: Result<T?, Error>!
        context.performAndWait {
            defer { context.reset() }
            result = Result {
                guard let record = try fetchOne(key), let data = record.value(forKey: "payload") as? Data else { return nil }
                return try JSONDecoder().decode(type, from: data)
            }
        }
        return try result.get()
    }
    func save<T: Encodable>(_ value: T, key: String) throws {
        let data = try JSONEncoder().encode(value)
        var failure: Error?
        context.performAndWait {
            defer { context.reset() }
            do {
                if key == Self.conversationsKey {
                    try deleteExact(Self.conversationsIndexKey)
                    try deletePrefix(Self.conversationItemPrefix)
                }
                try upsert(key, data: data)
                try context.save()
            } catch { context.rollback(); failure = error }
        }
        if let failure = failure { throw failure }
    }
    func delete(_ key: String) throws {
        var failure: Error?
        context.performAndWait {
            defer { context.reset() }
            do {
                try deleteExact(key)
                if key == Self.conversationsKey {
                    try deleteExact(Self.conversationsIndexKey)
                    try deletePrefix(Self.conversationItemPrefix)
                }
                try context.save()
            } catch { context.rollback(); failure = error }
        }
        if let failure = failure { throw failure }
    }
}
