import Foundation
import XCTest
@testable import MacLoungeKit

final class WiFiHintTests: XCTestCase {
    private let lan = WiFiSubnet(address: "192.168.4.2", mask: "255.255.255.0")

    func testUSBHintRoundTripsAndOlderPhonesCanOmitIt() throws {
        let status = PhoneStatus(action: nil, wifiAddress: "192.168.4.14")
        let wire = try JSONEncoder().encode(status)
        XCTAssertEqual(try JSONDecoder().decode(PhoneStatus.self, from: wire).wifiAddress, "192.168.4.14")
        XCTAssertNil(try JSONDecoder().decode(PhoneStatus.self, from: Data("{}".utf8)).wifiAddress)
        XCTAssertNil(try JSONDecoder().decode(PhoneStatus.self, from: Data(#"{"wifiAddress":42}"#.utf8)).wifiAddress)
    }

    func testRejectsOffLinkPublicLoopbackBroadcastSelfAndInvalidHints() throws {
        let network = try XCTUnwrap(lan)
        for ip in ["192.168.4.0", "192.168.4.255", "192.168.4.2", "192.168.5.9", "127.0.0.1",
                   "8.8.8.8", "169.254.0.2", "localhost", "192.168.4.9:80", "192.168.4.9\0bad"] {
            XCTAssertFalse(network.accepts(ip), ip)
        }
        XCTAssertTrue(network.accepts("192.168.4.9"))
        XCTAssertNil(WiFiSubnet(address: "172.32.4.1", mask: "255.255.255.0"))
        XCTAssertNil(WiFiSubnet(address: "10.0.0.1", mask: "0.0.0.0"))
        XCTAssertNil(WiFiSubnet(address: "10.0.0.1", mask: "255.0.255.0"))
    }

    func testHintExpiresOnTimeoutOrNetworkChangeAndCanBeCleared() {
        var hint = WiFiHint()
        hint.learn("192.168.4.9", on: lan, now: 1)
        XCTAssertEqual(hint.address(on: lan, now: 60), "192.168.4.9")
        XCTAssertNil(hint.address(on: nil, now: 2))
        XCTAssertNil(hint.address(on: WiFiSubnet(address: "192.168.4.3", mask: "255.255.255.0"), now: 2))
        XCTAssertNil(hint.address(on: lan, now: 61))
        hint.learn(nil, on: lan, now: 2)
        XCTAssertNil(hint.address(on: lan, now: 3))
    }
}
