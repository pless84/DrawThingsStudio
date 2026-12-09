import XCTest
@testable import DrawThingsStudio

private final class NoKeychain: KeychainService {
    func string(for account: String) -> String? { nil }
    func set(_ value: String, for account: String) -> Bool { true }
    func removeValue(for account: String) -> Bool { true }
}

final class LLMModelChoiceTests: XCTestCase {

    // MARK: Which model is sent

    func testAutomaticUsesTheOneLoadedModel() throws {
        XCTAssertEqual(try OpenAICompatibleClient.chooseModel(requested: "default", loaded: ["cydonia"]), "cydonia")
    }

    func testAutomaticWithSeveralLoadedModelsAsksForAChoice() {
        XCTAssertThrowsError(try OpenAICompatibleClient.chooseModel(requested: "default",
                                                                    loaded: ["cydonia", "cydonia:2"])) { error in
            let text = error.localizedDescription
            XCTAssertTrue(text.contains("cydonia, cydonia:2"), text)
            XCTAssertTrue(text.contains("Settings"), text)
        }
    }

    func testAutomaticWithNoLoadedListLeavesItToTheServer() throws {
        XCTAssertEqual(try OpenAICompatibleClient.chooseModel(requested: "default", loaded: nil), "default")
    }

    func testAutomaticWithNothingLoadedAsksForAChoice() {
        XCTAssertThrowsError(try OpenAICompatibleClient.chooseModel(requested: "default", loaded: [])) { error in
            XCTAssertTrue(error.localizedDescription.contains("No model is loaded"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("Settings"), error.localizedDescription)
        }
    }

    func testAnInstanceCountsAsLoaded() {
        XCTAssertTrue(OpenAICompatibleClient.isLoaded("cydonia", in: ["cydonia:2"]))
        XCTAssertTrue(OpenAICompatibleClient.isLoaded("cydonia", in: ["cydonia"]))
        XCTAssertFalse(OpenAICompatibleClient.isLoaded("cydonia", in: ["cydonia-24b"]))
        XCTAssertFalse(OpenAICompatibleClient.isLoaded("cydonia", in: []))
        XCTAssertTrue(OpenAICompatibleClient.isLoaded("qwen3", in: ["qwen3:12"]))
        XCTAssertFalse(OpenAICompatibleClient.isLoaded("qwen3", in: ["qwen3:abliterated"]))
        XCTAssertFalse(OpenAICompatibleClient.isLoaded("qwen3", in: ["qwen3:"]))
    }

    func testAChosenModelIsSentEvenWhenSeveralAreLoaded() throws {
        XCTAssertEqual(try OpenAICompatibleClient.chooseModel(requested: "qwen3", loaded: ["a", "b"]), "qwen3")
    }

    // MARK: Settings

    private func makeSettings() -> (AppSettings, UserDefaultsSettingsStore) {
        let defaults = UserDefaults(suiteName: "LLMModelChoiceTests-\(UUID().uuidString)")!
        let store = UserDefaultsSettingsStore(defaults: defaults)
        return (AppSettings(store: store, keychain: NoKeychain()), store)
    }

    func testLMStudioClientUsesTheChosenModelOrAutomatic() throws {
        let (settings, _) = makeSettings()
        settings.selectedProvider = LLMProviderType.lmStudio.rawValue
        XCTAssertEqual(settings.createLLMClient().defaultModel, OpenAICompatibleClient.automaticModel)
        settings.lmStudioModel = "cydonia-24b-v4.3-mlx"
        XCTAssertEqual(settings.createLLMClient().defaultModel, "cydonia-24b-v4.3-mlx")
    }

    func testJanClientUsesTheChosenModel() throws {
        let (settings, _) = makeSettings()
        settings.selectedProvider = LLMProviderType.jan.rawValue
        XCTAssertEqual(settings.createLLMClient().defaultModel, OpenAICompatibleClient.automaticModel)
        settings.janModel = "llama"
        XCTAssertEqual(settings.createLLMClient().defaultModel, "llama")
    }

    func testChosenModelsAreSavedAndReset() {
        let (settings, store) = makeSettings()
        settings.lmStudioModel = "m1"
        settings.janModel = "m2"
        let reloaded = AppSettings(store: store, keychain: NoKeychain())
        XCTAssertEqual(reloaded.lmStudioModel, "m1")
        XCTAssertEqual(reloaded.janModel, "m2")
        reloaded.resetToDefaults()
        XCTAssertEqual(reloaded.lmStudioModel, "")
        XCTAssertEqual(reloaded.janModel, "")
    }

    // MARK: Picker entries

    func testPickerListsLoadedModelsFirstAndDropsEmbeddings() {
        let choices = LLMModelChoices(available: ["qwen3", "cydonia", "text-embedding-nomic", "cydonia:2"],
                                      loaded: ["cydonia", "cydonia:2"])
        XCTAssertEqual(choices.models, ["cydonia", "cydonia:2", "qwen3"])
        XCTAssertEqual(choices.loaded, ["cydonia", "cydonia:2"])
    }

    func testPickerKeepsASavedModelTheServerNoLongerLists() {
        let choices = LLMModelChoices(available: ["a"], loaded: [])
        XCTAssertEqual(choices.entries(keeping: "gone"), ["gone", "a"])
        XCTAssertEqual(choices.entries(keeping: "a"), ["a"])
        XCTAssertEqual(choices.entries(keeping: ""), ["a"])
    }
}
