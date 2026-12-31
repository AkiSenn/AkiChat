import XCTest

final class InteractionTests: XCTestCase {
    private func launch(_ count: Int, searchCredential: Bool = false) -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["--ui-fixture", String(count)]
        if searchCredential { app.launchArguments += ["--ui-search-credential"] }
        app.launch(); XCTAssertTrue(app.buttons["model-selector"].waitForExistence(timeout: 15))
        return app
    }
    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
    func testEmptyChatKeyboardDrawerAndProviderModelSwitching() {
        let app = launch(0)
        XCTAssertTrue(app.buttons["model-selector"].label.contains("DeepSeek"))
        let input = app.textViews["message-input"]; XCTAssertTrue(input.exists)
        input.tap(); input.typeText("draft remains")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["model-selector"].tap()
        XCTAssertTrue(app.textFields["model-search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["choose-model-deepseek-v4-pro"].tap()
        XCTAssertTrue(app.buttons["model-selector"].label.contains("deepseek-v4-pro"))
        XCTAssertEqual(input.value as? String, "draft remains")
        app.buttons["model-selector"].tap()
        let search = app.textFields["model-search"]; search.tap(); search.typeText("Tencent")
        app.buttons["choose-model-deepseek-v4.1-flash"].tap()
        XCTAssertTrue(app.buttons["model-selector"].label.contains("Tencent Gateway"))
        app.buttons["会话抽屉"].tap()
        XCTAssertTrue(app.navigationBars["对话空间"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["model-selector"].exists)
        capture(app, name: "empty-after-switch-keyboard-drawer")
        let suggestion = app.buttons["suggestion-list.bullet.indent"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        suggestion.tap()
        XCTAssertEqual(input.value as? String, "帮我梳理一个复杂问题的思路\n\ndraft remains")
    }
    func testFavoriteSearchKeepsOtherFavoritesWhenNothingMatches() {
        let app = launch(0)
        app.buttons["model-selector"].tap()
        let search = app.textFields["model-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("deepseek-flash")
        XCTAssertTrue(app.buttons["choose-model-deepseek-flash"].waitForExistence(timeout: 5))
        app.buttons["收藏模型"].tap()
        XCTAssertTrue(app.buttons["取消收藏"].waitForExistence(timeout: 5))
        app.buttons["清空搜索"].tap()
        search.tap()
        search.typeText("deepseek-v4-pro")
        let pro = app.buttons["choose-model-deepseek-v4-pro"]
        XCTAssertTrue(pro.waitForExistence(timeout: 5))
        let favorites = app.buttons["model-favorites-only"]
        favorites.tap()
        let miss = app.staticTexts["收藏中没有匹配的模型。可清空搜索或关闭“只看收藏”。"]
        XCTAssertTrue(miss.waitForExistence(timeout: 5))
        XCTAssertFalse(pro.exists)
        app.buttons["清空搜索"].tap()
        XCTAssertTrue(app.buttons["choose-model-deepseek-flash"].waitForExistence(timeout: 5))
        XCTAssertFalse(miss.exists)
        favorites.tap()
        XCTAssertTrue(pro.waitForExistence(timeout: 5))
    }
    func testLibrarySearchMissClearsWithoutRefreshing() {
        let app = launch(0)
        app.buttons["model-selector"].tap()
        let library = app.buttons["DeepSeek 模型库"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        let search = app.textFields["model-library-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("absent-model")
        let miss = app.staticTexts["没有匹配的模型。请清空搜索或更换关键词。"]
        XCTAssertTrue(miss.waitForExistence(timeout: 5))
        app.buttons["清空搜索"].tap()
        XCTAssertTrue(app.buttons["setup-model-deepseek-flash"].waitForExistence(timeout: 5))
        XCTAssertFalse(miss.exists)
    }
    func testManualDuplicateKeepsEditorAndAllowsCorrection() {
        let app = launch(0)
        app.buttons["model-selector"].tap()
        let library = app.buttons["DeepSeek 模型库"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        let add = app.buttons["add-manual-model"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let field = app.textFields["manual-model-id"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(" deepseek-flash ")
        app.navigationBars["编辑模型"].buttons["保存"].tap()
        let error = app.staticTexts["model-id-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("已有此模型 ID"))
        field.tap()
        field.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        app.navigationBars["编辑模型"].buttons["保存"].tap()
        XCTAssertTrue(app.buttons["setup-model-deepseek-flash2"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["setup-model-deepseek-flash"].exists)
        capture(app, name: "manual-model-after-correction")
    }

    func testConfiguredChatHasOneStopAndKeepsModelLibrary() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "0", "--ui-search-credential", "--ui-pending"]
        app.launch()
        let selector = app.buttons["model-selector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["configure-api"].exists)
        let input = app.textViews["message-input"]
        input.tap(); input.typeText("hello")
        app.buttons["发送"].tap()
        let stop = app.buttons["停止生成"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["停止"].exists)
        XCTAssertGreaterThanOrEqual(stop.frame.height, 44)
        capture(app, name: "single-stop")
        stop.tap()
        XCTAssertTrue(app.buttons["发送"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["已停止 · 内容已保留"].waitForExistence(timeout: 5))
        input.tap(); input.typeText("next draft")
        selector.tap()
        app.buttons["choose-model-deepseek-v4-pro"].tap()
        let retry = app.buttons["重试回答"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["已停止 · 内容已保留"].exists)
        stop.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "next draft")
        XCTAssertTrue(selector.label.contains("deepseek-v4-pro"))
        selector.tap()
        let library = app.buttons["DeepSeek 模型库"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        capture(app, name: "provider-model-library")
        library.tap()
        XCTAssertTrue(app.navigationBars["模型库"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["add-manual-model"].exists)
    }
    func testWelcomeOpensProvidersAndSimpleAddFormDirectly() {
        let app = launch(0)
        app.buttons["configure-api"].tap()
        XCTAssertTrue(app.navigationBars["API 服务商"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["按你的节奏"].exists)
        let add = app.buttons["add-api-provider"]
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap()
        XCTAssertTrue(app.textFields["provider-name"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["provider-url"].exists)
        XCTAssertTrue(app.secureTextFields["provider-key"].exists)
        XCTAssertTrue(app.buttons["save-discover-models"].exists)
        XCTAssertFalse(app.textFields["默认模型 ID（可选）"].exists)
        XCTAssertFalse(app.textFields["默认模型显示名称（可选）"].exists)
        capture(app, name: "stage-a-simple-api-form")
        let menu = app.buttons["protocol-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        XCTAssertTrue(app.buttons["Anthropic Messages API"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["OpenAI Responses API"].exists)
        XCTAssertFalse(app.buttons["WorkBuddy2API Hub"].exists)
        capture(app, name: "three-protocols")
        app.buttons["Anthropic Messages API"].tap()
        app.buttons["取消"].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["model-selector"].exists)
    }
    func testThinkingButtonOpensPanelAndOffRemainsClickable() {
        let app = launch(0)
        let input = app.textViews["message-input"]; input.tap(); input.typeText("keep draft")
        let button = app.buttons["thinking-button"]
        button.tap()
        XCTAssertTrue(app.navigationBars["深度思考"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["会话控制台"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let toggle = app.switches["thinking-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); toggle.tap()
        app.buttons["thinking-panel-close"].tap()
        XCTAssertEqual(button.value as? String, "已关闭"); XCTAssertTrue(button.isEnabled)
        button.tap(); XCTAssertTrue(toggle.waitForExistence(timeout: 5)); toggle.tap()
        app.buttons["thinking-effort-picker"].tap()
        let low = app.buttons["low"].firstMatch
        XCTAssertTrue(low.waitForExistence(timeout: 5)); low.tap()
        app.buttons["thinking-panel-close"].tap()
        XCTAssertEqual(button.value as? String, "已开启"); XCTAssertTrue(button.label.contains("low"))
        XCTAssertEqual(input.value as? String, "keep draft")
        button.tap(); XCTAssertEqual(toggle.value as? String, "1")
        capture(app, name: "thinking-panel-actual-button-event")
    }
    func testForcedThinkingUnknownModelAndDuplicateControlsAbsent() {
        let app = launch(0)
        app.buttons["model-selector"].tap()
        app.textFields["model-search"].tap(); app.textFields["model-search"].typeText("fixed-thinking")
        app.buttons["choose-model-fixed-thinking"].tap()
        app.buttons["thinking-button"].tap()
        XCTAssertTrue(app.staticTexts["thinking-forced"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["thinking-toggle"].isEnabled)
        app.buttons["thinking-panel-close"].tap()
        XCTAssertEqual(app.buttons["thinking-button"].value as? String, "已开启")
        app.buttons["model-selector"].tap(); app.buttons["choose-model-deepseek-v4-pro"].tap()
        app.buttons["thinking-button"].tap()
        XCTAssertTrue(app.navigationBars["深度思考"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["thinking-toggle"].exists)
        app.buttons["thinking-panel-close"].tap()
        app.buttons["会话控制台"].tap()
        XCTAssertTrue(app.navigationBars["会话控制台"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["thinking-toggle"].exists)
        XCTAssertFalse(app.staticTexts["模型思考设置"].exists)
        XCTAssertFalse(app.segmentedControls["search-mode-picker"].exists)
        XCTAssertFalse(app.buttons["search-provider-picker"].exists)
        app.buttons["完成"].tap()
        app.buttons["search-button"].tap()
        XCTAssertTrue(app.staticTexts["search-auto-unavailable"].waitForExistence(timeout: 5))
        let modes = app.segmentedControls["search-mode-picker"]
        XCTAssertTrue(modes.waitForExistence(timeout: 5))
        XCTAssertFalse(modes.buttons["自动搜索"].exists)
        modes.buttons["每次搜索"].tap()
        XCTAssertTrue(modes.buttons["每次搜索"].isSelected)
        modes.buttons["关闭"].tap()
        XCTAssertTrue(modes.buttons["关闭"].isSelected)
        capture(app, name: "search-panel-no-tool-model")
    }
    func testResponsesCanClearLegacyAutoSearchFromComposer() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "0", "--ui-legacy-auto"]
        app.launch()
        let search = app.buttons["search-button"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let clear = app.buttons["关闭自动搜索"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let picker = app.segmentedControls["search-mode-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.buttons["关闭"].isSelected)
        XCTAssertFalse(picker.buttons["自动搜索"].exists)
        app.buttons["search-panel-close"].tap()
        search.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.buttons["关闭"].isSelected)
    }

    func testSearchPanelWorksWithoutSourceAndWithConsentAndModes() {
        var app = launch(0)
        let button = app.buttons["search-button"]
        XCTAssertEqual(button.value as? String, "已关闭"); button.tap()
        XCTAssertTrue(app.navigationBars["联网搜索"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["add-search-provider"].firstMatch.exists)
        XCTAssertTrue(app.switches["search-consent-toggle"].exists)
        XCTAssertFalse(app.navigationBars["会话控制台"].exists)
        app.buttons["search-panel-close"].tap(); XCTAssertTrue(button.isEnabled)
        app.terminate()
        app = launch(0, searchCredential: true)
        app.buttons["search-button"].tap()
        let mode = app.segmentedControls["search-mode-picker"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5)); mode.buttons["每次搜索"].tap()
        app.scrollViews.firstMatch.swipeUp()
        app.switches["search-consent-toggle"].tap()
        app.buttons["search-panel-close"].tap()
        XCTAssertEqual(app.buttons["search-button"].value as? String, "已开启")
        app.buttons["search-button"].tap(); mode.buttons["自动搜索"].tap()
        app.buttons["search-panel-close"].tap()
        XCTAssertEqual(app.buttons["search-button"].value as? String, "已开启")
        app.buttons["search-button"].tap(); mode.buttons["关闭"].tap()
        app.buttons["search-panel-close"].tap()
        XCTAssertEqual(app.buttons["search-button"].value as? String, "已关闭")
        app.buttons["search-button"].tap()
        XCTAssertTrue(app.navigationBars["联网搜索"].waitForExistence(timeout: 5))
        capture(app, name: "search-panel-actual-button-event")
    }
    func testCharacterPendingPinKeepsTheCorrectSameNamedProvider() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "0", "--ui-characters", "--ui-character-pending-pin"]
        app.launch()
        XCTAssertTrue(app.buttons["model-selector"].waitForExistence(timeout: 15))
        app.buttons["会话抽屉"].tap()
        app.buttons["character-library"].tap()
        let role = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "星海旅人")).firstMatch
        XCTAssertTrue(role.waitForExistence(timeout: 5))
        role.tap()
        let hint = app.staticTexts["character-model-unavailable"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertTrue(hint.label.contains("deepseek-flash"))
        let start = app.buttons["start-character-chat"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled)
        let manage = app.buttons["character-manage-models"]
        if !manage.isHittable { app.scrollViews.firstMatch.swipeUp() }
        manage.tap()
        XCTAssertTrue(app.buttons["setup-model-deepseek-v4.1-flash"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["setup-model-deepseek-flash"].exists)
    }

    func testCharacterLibraryCreatesLocalGreetingAndKeepsRealModelSelector() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-fixture", "0", "--ui-characters"]; app.launch()
        XCTAssertTrue(app.buttons["model-selector"].waitForExistence(timeout: 15))
        app.buttons["会话抽屉"].tap(); app.buttons["character-library"].tap()
        XCTAssertTrue(app.navigationBars["角色库"].waitForExistence(timeout: 5))
        app.buttons["import-character"].tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
        let role = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "星海旅人")).firstMatch
        XCTAssertTrue(role.waitForExistence(timeout: 5)); role.tap()
        let start = app.buttons["start-character-chat"]
        if !start.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(start.waitForExistence(timeout: 5)); start.tap()
        XCTAssertTrue(app.buttons["model-selector"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["model-selector"].label.contains("星海旅人"))
        XCTAssertTrue(app.staticTexts["开场白 · 本地"].exists)
        XCTAssertFalse(app.buttons["重试回答"].exists)
        app.buttons["model-selector"].tap(); app.buttons["choose-model-deepseek-v4-pro"].tap()
        XCTAssertTrue(app.buttons["model-selector"].label.contains("星海旅人"))
        XCTAssertTrue(app.buttons["model-selector"].label.contains("deepseek-v4-pro"))
        capture(app, name: "character-chat-local-opening-and-model")
    }
    func testLongPressForkOpensPrefixAndOriginalStillHasLaterTurns() {
        let app = launch(4)
        let target = app.staticTexts["Retry fixture 2"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.press(forDuration: 1.0)
        let fork = app.buttons["从此处分叉"]
        XCTAssertTrue(fork.waitForExistence(timeout: 5))
        fork.tap()
        let retries = app.buttons.matching(NSPredicate(format: "label == %@", "重试回答"))
        let changed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: retries.element(boundBy: 1))
        wait(for: [changed], timeout: 5)
        XCTAssertEqual(retries.count, 1)
        XCTAssertTrue(target.exists)
        app.buttons["会话抽屉"].tap()
        let original = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS %@)", "Fixture 4 messages", "分叉")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        original.tap()
        XCTAssertTrue(retries.element(boundBy: 1).waitForExistence(timeout: 5))
    }

    func testCancelEditOfOlderQuestionKeepsEditorAndLaterTurns() {
        let app = launch(4)
        let edits = app.buttons.matching(NSPredicate(format: "label == %@", "编辑并重新发送"))
        XCTAssertTrue(edits.element(boundBy: 1).waitForExistence(timeout: 5))
        edits.element(boundBy: 0).tap()
        let submit = app.buttons["submit-message-edit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        submit.tap()
        let warning = app.alerts["替换这条消息并删除后续对话？"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.buttons["删除并重新发送"].exists)
        warning.buttons["取消"].tap()
        XCTAssertTrue(submit.isHittable)
        app.navigationBars["编辑消息"].buttons["取消"].tap()
        XCTAssertTrue(app.staticTexts["Retry fixture 2"].waitForExistence(timeout: 5))
        XCTAssertEqual(edits.count, 2)
    }
    func testCancelRetryOfOlderAnswerPreservesNextTurn() {
        let app = launch(4)
        let retries = app.buttons.matching(NSPredicate(format: "label == %@", "重试回答"))
        XCTAssertTrue(retries.element(boundBy: 1).waitForExistence(timeout: 5))
        retries.element(boundBy: 0).tap()
        let warning = app.alerts["重新生成这条回答？"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.buttons["删除并重新生成"].exists)
        warning.buttons["取消"].tap()
        XCTAssertEqual(retries.count, 2)
        XCTAssertTrue(app.staticTexts["Retry fixture 2"].exists)
    }
    func testHistorySearchOpensMatchedMessageAcrossSessions() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "1000", "--ui-history-search"]
        app.launch()
        XCTAssertTrue(app.buttons["新建对话"].waitForExistence(timeout: 15))
        app.buttons["新建对话"].tap()
        app.buttons["会话抽屉"].tap()
        let search = app.textFields["history-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("aurora")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Fixture 1000", "Aurora")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let hit = app.staticTexts["Find Aurora here"]
        let visible = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: hit)
        wait(for: [visible], timeout: 8)
        XCTAssertTrue(app.buttons["返回最新消息"].exists)
        app.buttons["返回最新消息"].tap()
        XCTAssertTrue(app.staticTexts["History row 998"].waitForExistence(timeout: 5))
    }
    func testDrawerMarkdownOpensSystemShare() {
        let app = launch(4)
        app.buttons["会话抽屉"].tap()
        let menu = app.buttons["history-export"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.tap()
        let markdown = app.buttons["导出当前会话 Markdown"]
        XCTAssertTrue(markdown.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["备份当前会话 JSON"].exists)
        XCTAssertTrue(app.buttons["备份全部会话 JSON"].exists)
        markdown.tap()
        let share = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label BEGINSWITH %@ OR label IN %@",
            "ActivityListView", "AkiChat-Chat-", ["存储到文件", "Save to Files"])).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 12))
        capture(app, name: "markdown-system-share")
    }
    func testHundredMessageScrollAndModelPanel() {
        let app = launch(100)
        app.scrollViews.firstMatch.swipeDown()
        app.buttons["model-selector"].tap()
        XCTAssertTrue(app.textFields["model-search"].waitForExistence(timeout: 5))
        capture(app, name: "model-panel-100-messages")
        app.buttons["完成"].tap()
        capture(app, name: "chat-100-messages")
    }
    func testFiveHundredMessageScrollAndReturnLatest() {
        let app = launch(500)
        app.scrollViews.firstMatch.swipeDown(); app.scrollViews.firstMatch.swipeDown()
        let latest = app.buttons["返回最新消息"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5)); latest.tap()
        app.buttons["会话抽屉"].tap()
        XCTAssertTrue(app.navigationBars["对话空间"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap(); capture(app, name: "chat-500-messages-dark")
    }
}
