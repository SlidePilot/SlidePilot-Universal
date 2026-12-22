import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotRemoteProtocol

struct MessageTests {
    private static let presentation = PresentationID()
    private static let image = EncodedImage(format: .jpeg, pixelWidth: 1600, pixelHeight: 900, data: Data([1, 2, 3]))

    static let hostMessages: [HostMessage] = [
        .presentations([
            PresentationSummary(id: presentation, title: "Talk.pdf", slideCount: 12),
            PresentationSummary(id: PresentationID(), title: "Lecture.pdf", slideCount: 40),
        ]),
        .status(PresentationStatus(presentationID: presentation, slideIndex: 3, slideCount: 12, curtain: .black, notesRTF: Data(#"{\\rtf1 Mention the demo}"#.utf8))),
        .status(PresentationStatus(presentationID: presentation, slideIndex: 0, slideCount: 1, curtain: .none, notesRTF: nil)),
        .slideImages(SlideImages(presentationID: presentation, slideIndex: 11, current: image, next: nil, notes: image)),
        .presentationClosed(presentation),
        .trustRemoved,
        .time(presentation, RemoteTime(mode: .timer, timerDuration: 1200, elapsed: 61.25, isRunning: true)),
        .time(presentation, RemoteTime(mode: .stopwatch, timerDuration: 0, elapsed: 0, isRunning: false)),
        .zoom(presentation, RemoteZoom(scale: 2.5, x: 0.2, y: 0.6)),
    ]

    static let controllerMessages: [ControllerMessage] = [
        .selectPresentation(presentation, imageSize: PixelSize(width: 1170, height: 2532)),
        .setImageSize(PixelSize(width: 800, height: 600)),
        .nextSlide,
        .previousSlide,
        .setCurtain(.white),
        .setCurtain(.none),
        .pointerMoved(PointerPosition(x: 0.25, y: 0.75)),
        .pointerFinished,
        .setTimeRunning(true),
        .setTimeRunning(false),
        .resetTime,
        .setTimer(seconds: 900),
        .turnOffTimer,
        .setEndTime(secondsSince1970: 1_800_003_600),
        .setZoom(RemoteZoom(scale: 1, x: 0, y: 0), slideIndex: 0, animated: true),
        .setZoom(RemoteZoom(scale: 3, x: 0.5, y: 0.25), slideIndex: 7, animated: false),
    ]

    @Test(arguments: hostMessages)
    func hostMessageRoundTrips(_ message: HostMessage) throws {
        #expect(try HostMessage.fromWire(message.wireData()) == message)
    }

    @Test(arguments: controllerMessages)
    func controllerMessageRoundTrips(_ message: ControllerMessage) throws {
        #expect(try ControllerMessage.fromWire(message.wireData()) == message)
    }

    @Test func unknownTypeIsSkippedNotRejected() throws {
        let future = Data(#"{"type":"laserColor","payload":"red"}"#.utf8)
        #expect(try ControllerMessage.fromWire(future) == nil)
        #expect(try HostMessage.fromWire(future) == nil)
    }

    @Test func malformedMessageIsRejected() {
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data("not json".utf8))
        }
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data(#"{"type":"setCurtain","payload":3}"#.utf8))
        }
        #expect(throws: RemoteProtocolError.invalidMessage) {
            try ControllerMessage.fromWire(Data(#"{"type":"pointerMoved","payload":{"x":0.5}}"#.utf8))
        }
    }

    // MARK: Additions by newer peers (ADR 0017)

    @Test func unknownCurtainCommandIsSkippedNotRejected() throws {
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"setCurtain","payload":"gray"}"#.utf8)) == nil)
    }

    // The freeze (CUR-05) is a curtain value of 2.1: a 2.0 peer treats it like "gray" above.
    @Test func freezeCommandIsReadByThisVersion() throws {
        #expect(try ControllerMessage.fromWire(Data(#"{"type":"setCurtain","payload":"frozen"}"#.utf8)) == .setCurtain(.frozen))
    }

    @Test func unknownCurtainInStatusReadsAsNoCurtain() throws {
        let id = Self.presentation.rawValue.uuidString
        let json = #"{"type":"status","payload":{"presentationID":"\#(id)","slideIndex":2,"slideCount":5,"curtain":"gray"}}"#
        let expected = PresentationStatus(presentationID: Self.presentation, slideIndex: 2, slideCount: 5, curtain: .none, notesRTF: nil)
        #expect(try HostMessage.fromWire(Data(json.utf8)) == .status(expected))
    }

    @Test func slideImagesInUnknownFormatAreSkipped() throws {
        let id = Self.presentation.rawValue.uuidString
        let image = #"{"format":"avif","pixelWidth":10,"pixelHeight":10,"data":"AQID"}"#
        let json = #"{"type":"slideImages","payload":{"presentationID":"\#(id)","slideIndex":0,"current":\#(image)}}"#
        #expect(try HostMessage.fromWire(Data(json.utf8)) == nil)
    }

    @Test func unknownFieldsAreIgnored() throws {
        let json = #"{"type":"pointerMoved","payload":{"x":0.5,"y":0.25,"color":"red"},"priority":1}"#
        #expect(try ControllerMessage.fromWire(Data(json.utf8)) == .pointerMoved(PointerPosition(x: 0.5, y: 0.25)))
    }

    @Test func pointerIsClampedToTheSlide() throws {
        #expect(PointerPosition(x: -0.5, y: 1.5) == PointerPosition(x: 0, y: 1))
        #expect(PointerPosition(x: .nan, y: .infinity) == PointerPosition(x: 0, y: 0))
        let decoded = try ControllerMessage.fromWire(Data(#"{"type":"pointerMoved","payload":{"x":2,"y":-1}}"#.utf8))
        #expect(decoded == .pointerMoved(PointerPosition(x: 1, y: 0)))
    }

    @Test func imageSizeIsAtLeastOnePixel() throws {
        #expect(PixelSize(width: 0, height: -10) == PixelSize(width: 1, height: 1))
        let decoded = try ControllerMessage.fromWire(Data(#"{"type":"setImageSize","payload":{"width":0,"height":0}}"#.utf8))
        #expect(decoded == .setImageSize(PixelSize(width: 1, height: 1)))
    }

    @Test func slideNumberIsOneBased() {
        let status = PresentationStatus(presentationID: PresentationID(), slideIndex: 0, slideCount: 3, curtain: .none, notesRTF: nil)
        #expect(status.slideNumber == 1)
    }

    // NAV-10; optional, so hosts and controllers of both kinds understand each other.
    @Test func counterIsOptional() throws {
        let id = Self.presentation.rawValue.uuidString
        let old = #"{"type":"status","payload":{"presentationID":"\#(id)","slideIndex":2,"slideCount":5,"curtain":"none"}}"#
        guard case .status(let plain) = try HostMessage.fromWire(Data(old.utf8)) else { Issue.record("no status"); return }
        #expect(plain.displayedCounter == SlideCounter(number: 3, count: 5))

        let counter = SlideCounter(number: 2, count: 4, step: SlideStep(index: 2, count: 3))
        let status = PresentationStatus(
            presentationID: Self.presentation, slideIndex: 2, slideCount: 5, curtain: .none, notesRTF: nil,
            counter: RemoteSlideCounter(counter)
        )
        guard case .status(let sent) = try HostMessage.fromWire(HostMessage.status(status).wireData()) else { Issue.record("no status"); return }
        #expect(sent == status)
        #expect(sent.displayedCounter == counter)
        #expect(sent.slideNumber == 3)
    }
}

struct VersionTests {
    @Test func negotiatesHighestCommonVersion() {
        #expect(ProtocolVersion.negotiate(local: 1...3, peer: 2...5) == 3)
        #expect(ProtocolVersion.negotiate(local: 1...1, peer: 1...1) == 1)
        #expect(ProtocolVersion.negotiate(local: 1...2, peer: 3...4) == nil)
    }

    @Test func mismatchTellsWhichSideIsOutdated() {
        #expect(VersionMismatch(local: 3...4, peer: 1...2).peerNeedsUpdate)
        #expect(!VersionMismatch(local: 1...2, peer: 3...4).peerNeedsUpdate)
    }
}

struct DiscoveryTests {
    @Test func listsOtherInstancesButNeverItself() {
        let me = InstanceID()
        let other = InstanceID()
        #expect(RemoteDiscovery.shouldList(txtRecord: RemoteDiscovery.txtRecord(for: other), localInstanceID: me))
        #expect(!RemoteDiscovery.shouldList(txtRecord: RemoteDiscovery.txtRecord(for: me), localInstanceID: me))
    }

    @Test func ignoresServicesWithoutValidID() {
        #expect(!RemoteDiscovery.shouldList(txtRecord: [:], localInstanceID: InstanceID()))
        #expect(!RemoteDiscovery.shouldList(txtRecord: ["id": "nope"], localInstanceID: InstanceID()))
    }

    @Test func recognizesDeniedLocalNetworkAccess() {
        // kDNSServiceErr_PolicyDenied; the others are NoAuth, NoSuchRecord and no error.
        #expect(RemoteDiscovery.isLocalNetworkDenied(dnsErrorCode: -65570))
        #expect(!RemoteDiscovery.isLocalNetworkDenied(dnsErrorCode: -65555))
        #expect(!RemoteDiscovery.isLocalNetworkDenied(dnsErrorCode: -65554))
        #expect(!RemoteDiscovery.isLocalNetworkDenied(dnsErrorCode: 0))
    }

    @Test func advertisesVersion() {
        #expect(RemoteDiscovery.txtRecord(for: InstanceID())["v"] == String(ProtocolVersion.current))
    }
}
