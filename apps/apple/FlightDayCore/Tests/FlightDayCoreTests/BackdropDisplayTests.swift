import Foundation
import CoreGraphics
import Testing
@testable import FlightDayCore
@testable import FlightDayUI

/// BackdropView fetches a picture once, never swaps in another picture, and credits only the picture on screen.
@MainActor @Suite struct BackdropDisplayTests {
    private final class Fetches { var ids: [String] = [] }

    private static let image: DecodedImage = {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return DecodedImage(cg: ctx.makeImage()!, luminance: 0.3)
    }()

    private static let prelaunch = Backdrop.curated.first { $0.id == "nasa:NHQ202208310004" }

    /// Cold dashboard, the requested picture fails (a timeout): exactly one fetch of that picture, no retry and no other
    /// picture even though every other picture would load, so the view shows the theme colour and credits nothing.
    @Test func coldFailureFetchesOnceAndShowsTheThemeColour() async throws {
        for requested in [Backdrop.dawn, try #require(Self.prelaunch)] {
            let fetches = Fetches()
            let shown = await BackdropDisplay.load(requested, showing: nil) { b in
                fetches.ids.append(b.id)
                return b.id == requested.id ? nil : Self.image
            }
            #expect(fetches.ids == [requested.id], "\(requested.id)")
            #expect(shown == nil)
            #expect(BackdropDisplay.credit(shown) == "")
        }
    }

    @Test func loadedPictureIsCreditedAsShown() async {
        let fetches = Fetches()
        let shown = await BackdropDisplay.load(.dawn, showing: nil) { b in fetches.ids.append(b.id); return Self.image }
        #expect(fetches.ids == [Backdrop.dawn.id])
        #expect(shown?.backdrop == .dawn)
        #expect(BackdropDisplay.credit(shown) == "Artemis I Rollout \u{2014} NASA/Joel Kowsky")
    }

    /// A later failure keeps the picture already on screen, and the credit stays that picture's, not the requested one's.
    @Test func laterFailureKeepsTheShownPictureAndItsCredit() async throws {
        let other = try #require(Self.prelaunch)
        let before = await BackdropDisplay.load(.dawn, showing: nil) { _ in Self.image }
        let fetches = Fetches()
        let after = await BackdropDisplay.load(other, showing: before) { b in fetches.ids.append(b.id); return nil }
        #expect(fetches.ids == [other.id])
        #expect(after?.backdrop == .dawn)
        #expect(BackdropDisplay.credit(after) == "Artemis I Rollout \u{2014} NASA/Joel Kowsky")
        #expect(!BackdropDisplay.credit(after).contains(other.title))
    }

    /// The theme colour is no picture: nothing is fetched, it replaces any picture on screen, and nothing is credited.
    @Test func themeColourFetchesNothingAndCreditsNothing() async {
        let before = await BackdropDisplay.load(.dawn, showing: nil) { _ in Self.image }
        let fetches = Fetches()
        let after = await BackdropDisplay.load(.themeColour, showing: before) { b in fetches.ids.append(b.id); return Self.image }
        #expect(fetches.ids.isEmpty)
        #expect(after == nil)
        #expect(BackdropDisplay.credit(after) == "")
        #expect(await ImageLoader.shared.backdrop(.themeColour, maxPixel: 64) == nil)
    }

    // MARK: Credit line (FD-STORE-6, R1 Major a)

    private static func shown(_ b: Backdrop) -> BackdropShown { BackdropShown(backdrop: b, image: image) }
    private static func begin(_ line: inout BackdropCreditLine, _ next: BackdropShown?) throws -> BackdropCreditLine.Fade {
        let fade = line.begin(next)
        return try #require(fade)
    }
    private static let dawnCredit = "Artemis I Rollout — NASA/Joel Kowsky"

    /// During the 1.2 s crossfade the outgoing picture's credit stays; the incoming credit appears once it is fully shown.
    @Test func creditChangesOnlyOnceTheIncomingPictureIsFullyShown() throws {
        let other = try #require(Self.prelaunch)
        var line = BackdropCreditLine()
        let first = try Self.begin(&line, Self.shown(.dawn))
        #expect(first.seconds == 0.4)
        #expect(line.credit == "")
        line.finish(first.id)
        #expect(line.credit == Self.dawnCredit)
        let fade = try Self.begin(&line, Self.shown(other))
        #expect(fade.seconds == 1.2)
        #expect(line.shown?.backdrop == other)
        #expect(line.credit == Self.dawnCredit, "the outgoing credit stays during the crossfade")
        line.finish(fade.id)
        #expect(line.credit == "Artemis I Prelaunch — NASA/Bill Ingalls")
    }

    /// Picture to theme colour: the credit is cleared only after the picture has faded out.
    @Test func pictureToColourClearsTheCreditAfterTheFade() throws {
        var line = BackdropCreditLine()
        let opened1 = try Self.begin(&line, Self.shown(.dawn))
        line.finish(opened1.id)
        let fade = try Self.begin(&line, nil)
        #expect(fade.seconds == 1.2)
        #expect(line.shown == nil)
        #expect(line.credit == Self.dawnCredit)
        line.finish(fade.id)
        #expect(line.credit == "")
    }

    /// A crossfade overtaken by a newer one never moves the credit; the newest one does when it ends. Showing the same
    /// picture again starts no crossfade.
    @Test func overtakenCrossfadeDoesNotMoveTheCredit() throws {
        let other = try #require(Self.prelaunch)
        var line = BackdropCreditLine()
        let opened2 = try Self.begin(&line, Self.shown(.dawn))
        line.finish(opened2.id)
        let stale = try Self.begin(&line, Self.shown(other))
        let newest = try Self.begin(&line, nil)
        line.finish(stale.id)
        #expect(line.credit == Self.dawnCredit)
        line.finish(newest.id)
        #expect(line.credit == "")
        let colourAgain = line.begin(nil)
        #expect(colourAgain == nil)
        let opened3 = try Self.begin(&line, Self.shown(.dawn))
        line.finish(opened3.id)
        let dawnAgain = line.begin(Self.shown(.dawn))
        #expect(dawnAgain == nil)
        #expect(line.credit == Self.dawnCredit)
    }
}
