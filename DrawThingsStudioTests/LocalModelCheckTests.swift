import XCTest
@testable import DrawThingsStudio

final class LocalModelCheckTests: XCTestCase {
    private let local: Set<String> = ["flux_2_klein_9b_kv_q6p.ckpt", "z_image_turbo_1.0_q8p.ckpt"]

    func testEmptyModelIsEmpty() {
        XCTAssertEqual(LocalModelCheck.evaluate(model: "", localFilenames: local), .empty)
        XCTAssertEqual(LocalModelCheck.evaluate(model: "  \n", localFilenames: local), .empty)
        XCTAssertNil(LocalModelCheck.empty.blockingError())
        XCTAssertNil(LocalModelCheck.empty.warning())
    }

    func testLocalFileIsLocal() {
        let check = LocalModelCheck.evaluate(model: "flux_2_klein_9b_kv_q6p.ckpt", localFilenames: local)
        XCTAssertEqual(check, .local)
        XCTAssertNil(check.blockingError())
        XCTAssertNil(check.warning())
    }

    func testSurroundingWhitespaceIsIgnored() {
        XCTAssertEqual(LocalModelCheck.evaluate(model: " z_image_turbo_1.0_q8p.ckpt\n", localFilenames: local), .local)
    }

    func testCloudCatalogNameIsBlockedWhenLocalListIsKnown() {
        let check = LocalModelCheck.evaluate(model: "flux-2-klein-9b-kv", localFilenames: local)
        XCTAssertEqual(check, .notInstalled(model: "flux-2-klein-9b-kv"))
        let error = check.blockingError()
        XCTAssertTrue(error?.contains("flux-2-klein-9b-kv") == true)
        XCTAssertTrue(error?.contains("Pick a local model") == true)
        XCTAssertNil(check.warning())
    }

    func testBlockingErrorNamesTheRole() {
        let check = LocalModelCheck.evaluate(model: "nope.ckpt", localFilenames: local)
        XCTAssertTrue(check.blockingError(role: "refiner model")?.hasPrefix("The refiner model “nope.ckpt”") == true)
    }

    func testUnknownLocalListWarnsButDoesNotBlock() {
        let check = LocalModelCheck.evaluate(model: "flux-2-klein-9b-kv", localFilenames: [])
        XCTAssertEqual(check, .unverified(model: "flux-2-klein-9b-kv"))
        XCTAssertNil(check.blockingError())
        let warning = check.warning()
        XCTAssertTrue(warning?.contains("flux-2-klein-9b-kv") == true)
        XCTAssertTrue(warning?.contains("Enable Model Browsing") == true)
    }

    func testSeveralModelsReturnFirstBlockingError() {
        let result = LocalModelCheck.evaluate(
            [("flux_2_klein_9b_kv_q6p.ckpt", "model"), ("flux-2-klein-9b-kv", "refiner model")],
            localFilenames: local
        )
        XCTAssertTrue(result.error?.hasPrefix("The refiner model “flux-2-klein-9b-kv”") == true)
        XCTAssertEqual(result.warnings, [])
    }

    func testSeveralModelsAllLocalOrEmptyPass() {
        let result = LocalModelCheck.evaluate(
            [("z_image_turbo_1.0_q8p.ckpt", "model"), ("", "refiner model")],
            localFilenames: local
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.warnings, [])
    }

    func testSeveralModelsWithUnknownLocalListWarnOncePerModel() {
        let result = LocalModelCheck.evaluate(
            [("a.ckpt", "model"), ("a.ckpt", "model"), ("b.ckpt", "refiner model"), ("", "model")],
            localFilenames: []
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.warnings.count, 2)
        XCTAssertTrue(result.warnings[0].contains("“a.ckpt”"))
        XCTAssertTrue(result.warnings[1].contains("refiner model “b.ckpt”"))
    }

    func testBlockingErrorSuggestsRefreshing() {
        let error = LocalModelCheck.notInstalled(model: "new.ckpt").blockingError()
        XCTAssertTrue(error?.contains("refresh the model list") == true)
    }

    func testSentModelsIncludeTheRefinerOnlyWhenItIsSent() {
        let grpc = LocalModelCheck.sentModels(model: "m", refinerModel: "r", sendsRefiner: true)
        XCTAssertEqual(grpc.map(\.model), ["m", "r"])
        XCTAssertEqual(grpc.map(\.role), ["model", "refiner model"])

        let http = LocalModelCheck.sentModels(
            model: "m", refinerModel: "r", sendsRefiner: false, modelRole: "Step 1 model"
        )
        XCTAssertEqual(http.map(\.model), ["m"])
        XCTAssertEqual(http.map(\.role), ["Step 1 model"])
    }

    func testRefinerNotSentDoesNotBlock() {
        let result = LocalModelCheck.evaluate(
            LocalModelCheck.sentModels(model: "z_image_turbo_1.0_q8p.ckpt", refinerModel: "cloud-name", sendsRefiner: false),
            localFilenames: local
        )
        XCTAssertNil(result.error)
    }

    func testRefinerIsSentOverTheTransportOfTheReusedClient() {
        XCTAssertTrue(LocalModelCheck.sendsRefiner(client: .grpc, settings: .http))
        XCTAssertFalse(LocalModelCheck.sendsRefiner(client: .http, settings: .grpc))
        XCTAssertTrue(LocalModelCheck.sendsRefiner(client: nil, settings: .grpc))
        XCTAssertFalse(LocalModelCheck.sendsRefiner(client: nil, settings: .http))
    }

    func testWarningDoesNotClaimDrawThingsSentNoList() {
        let warning = LocalModelCheck.unverified(model: "m").warning()
        XCTAssertEqual(warning?.contains("Draw Things sent no"), false)
        XCTAssertTrue(warning?.contains("no list of Draw Things' local models is loaded") == true)
    }

    func testPickerMarksNothingWhenTheLocalListIsUnknown() {
        XCTAssertNil(LocalModelCheck.knownLocalFilenames(nil))
        XCTAssertNil(LocalModelCheck.knownLocalFilenames([]))
        XCTAssertEqual(
            LocalModelCheck.knownLocalFilenames([DrawThingsModel(filename: "a.ckpt")]),
            ["a.ckpt"]
        )
    }

    func testMatchIsCaseSensitive() {
        // Draw Things looks files up by exact name.
        XCTAssertEqual(
            LocalModelCheck.evaluate(model: "FLUX_2_KLEIN_9B_KV_Q6P.CKPT", localFilenames: local),
            .notInstalled(model: "FLUX_2_KLEIN_9B_KV_Q6P.CKPT")
        )
    }
}
