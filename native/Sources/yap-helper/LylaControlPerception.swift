// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import Accelerate
import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

struct LylaFrameDiffResult: Sendable {
    var dHash: UInt64
    var unchanged: Bool
    var hammingDistance: Int
    var changedNormalizedRects: [LylaScreenRect]
    var unionNormalizedRect: LylaScreenRect?
    var tileHashes: [UInt64]
    var gridCols: Int
    var gridRows: Int
}

/// Ultra-fast SIMD/Accelerate frame diffing (<1 ms per Retina frame) for T3 unchanged-frame skipping
/// and stale-target visual verification before confirmed clicks.
enum LylaFrameDiffer {
    static let defaultCols = 8
    static let defaultRows = 6

    static func analyze(
        image: CGImage,
        previousHash: UInt64?,
        previousTiles: [UInt64]?,
        cols: Int = defaultCols,
        rows: Int = defaultRows
    ) -> LylaFrameDiffResult {
        let thumbW = cols * 9
        let thumbH = rows * 8
        var gray = [UInt8](repeating: 0, count: thumbW * thumbH)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok = gray.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: thumbW,
                height: thumbH,
                bitsPerComponent: 8,
                bytesPerRow: thumbW,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: thumbW, height: thumbH))
            return true
        }

        guard ok else {
            return LylaFrameDiffResult(
                dHash: 0, unchanged: false, hammingDistance: 64,
                changedNormalizedRects: [LylaScreenRect(x: 0, y: 0, width: 1, height: 1)],
                unionNormalizedRect: LylaScreenRect(x: 0, y: 0, width: 1, height: 1),
                tileHashes: [], gridCols: cols, gridRows: rows
            )
        }

        var tiles = [UInt64](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var h: UInt64 = 0
                var bit: UInt64 = 1
                for y in 0..<8 {
                    let rowOffset = (r * 8 + y) * thumbW + (c * 9)
                    for x in 0..<8 {
                        if gray[rowOffset + x] > gray[rowOffset + x + 1] { h |= bit }
                        bit &<<= 1
                    }
                }
                tiles[r * cols + c] = h
            }
        }

        let globalHash = computeGlobalDHash(from: gray, width: thumbW, height: thumbH)
        let hamming = previousHash.map { ($0 ^ globalHash).nonzeroBitCount } ?? 64

        guard let prevTiles = previousTiles, prevTiles.count == tiles.count else {
            return LylaFrameDiffResult(
                dHash: globalHash, unchanged: false, hammingDistance: hamming,
                changedNormalizedRects: [LylaScreenRect(x: 0, y: 0, width: 1, height: 1)],
                unionNormalizedRect: LylaScreenRect(x: 0, y: 0, width: 1, height: 1),
                tileHashes: tiles, gridCols: cols, gridRows: rows
            )
        }

        var changed: [LylaScreenRect] = []
        let tw = 1.0 / Double(cols)
        let th = 1.0 / Double(rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let idx = r * cols + c
                if (tiles[idx] ^ prevTiles[idx]).nonzeroBitCount >= 3 {
                    changed.append(LylaScreenRect(x: Double(c) * tw, y: Double(r) * th, width: tw, height: th))
                }
            }
        }

        let unchanged = hamming <= 1 && changed.isEmpty
        var unionRect: LylaScreenRect? = nil
        for rect in changed {
            unionRect = unionRect?.union(rect) ?? rect
        }
        if let u = unionRect {
            unionRect = u.expanded(by: 0.04).clamped(to: LylaScreenRect(x: 0, y: 0, width: 1, height: 1))
        }

        return LylaFrameDiffResult(
            dHash: globalHash, unchanged: unchanged, hammingDistance: hamming,
            changedNormalizedRects: changed, unionNormalizedRect: unionRect,
            tileHashes: tiles, gridCols: cols, gridRows: rows
        )
    }

    static func regionChanged(
        normalizedX: Double,
        normalizedY: Double,
        beforeTiles: [UInt64],
        afterTiles: [UInt64],
        cols: Int = defaultCols,
        rows: Int = defaultRows,
        threshold: Int = 5
    ) -> Bool {
        guard beforeTiles.count == cols * rows, afterTiles.count == cols * rows else { return false }
        let c = max(0, min(cols - 1, Int(normalizedX * Double(cols))))
        let r = max(0, min(rows - 1, Int(normalizedY * Double(rows))))
        let idx = r * cols + c
        return (beforeTiles[idx] ^ afterTiles[idx]).nonzeroBitCount >= threshold
    }

    private static func computeGlobalDHash(from gray: [UInt8], width: Int, height: Int) -> UInt64 {
        let gw = 9
        let gh = 8
        var small = [UInt8](repeating: 0, count: gw * gh)
        gray.withUnsafeBytes { srcRaw in
            small.withUnsafeMutableBytes { dstRaw in
                guard let srcBase = srcRaw.baseAddress, let dstBase = dstRaw.baseAddress else { return }
                var src = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcBase),
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                var dst = vImage_Buffer(
                    data: dstBase,
                    height: vImagePixelCount(gh),
                    width: vImagePixelCount(gw),
                    rowBytes: gw
                )
                _ = vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        var h: UInt64 = 0
        var bit: UInt64 = 1
        for y in 0..<8 {
            for x in 0..<8 {
                if small[y * gw + x] > small[y * gw + x + 1] { h |= bit }
                bit &<<= 1
            }
        }
        return h
    }
}

/// Apple Neural Engine accelerated OCR via `VNRecognizeTextRequest` (zero model download) for T3 fallback.
enum LylaVisionOCR {
    static func recognize(
        image: CGImage,
        displayBounds: LylaScreenRect,
        fast: Bool = true,
        languages: [String] = []
    ) async throws -> [LylaControlElement] {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { req, err in
                if let err {
                    continuation.resume(throwing: err)
                    return
                }
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                var out: [LylaControlElement] = []
                out.reserveCapacity(observations.count)
                for obs in observations {
                    guard let best = obs.topCandidates(1).first else { continue }
                    let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, best.confidence >= 0.45 else { continue }
                    let bb = obs.boundingBox
                    let x = displayBounds.x + bb.origin.x * displayBounds.width
                    let y = displayBounds.y + (1.0 - bb.origin.y - bb.size.height) * displayBounds.height
                    let w = bb.size.width * displayBounds.width
                    let h = bb.size.height * displayBounds.height
                    out.append(LylaControlElement(
                        index: 0,
                        role: "AXStaticText",
                        label: text,
                        frame: LylaScreenRect(x: x, y: y, width: w, height: h),
                        source: .visionOCR,
                        confidence: Double(best.confidence)
                    ))
                }
                continuation.resume(returning: out)
            }
            request.recognitionLevel = fast ? .fast : .accurate
            request.usesLanguageCorrection = !fast
            request.automaticallyDetectsLanguage = languages.isEmpty
            if !languages.isEmpty { request.recognitionLanguages = languages }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

/// One-shot `ScreenCaptureKit` capture for Tier-3 OCR escalation, excluding password managers
/// (1Password, Bitwarden, Apple Passwords, Keychain Access, etc.) and Yap's own process at the
/// macOS WindowServer compositor level.
enum LylaScreenCapturer {
    struct CapturedDisplay: Sendable {
        let image: CGImage
        let bounds: LylaScreenRect
        let scaleFactor: Double
    }

    enum CaptureError: Error {
        case permissionDenied
        case noDisplay
    }

    static func effectiveExcludedBundleIDs(extra: [String] = []) -> Set<String> {
        var set = LylaControlPrivacy.excludedPasswordManagerBundleIDs
        for id in extra {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { set.insert(trimmed) }
        }
        if let selfBundle = Bundle.main.bundleIdentifier, !selfBundle.isEmpty {
            set.insert(selfBundle)
        }
        return set
    }

    static func captureActiveDisplay(extraExcludedBundleIDs: [String] = []) async throws -> CapturedDisplay {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.permissionDenied }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }

        let excluded = effectiveExcludedBundleIDs(extra: extraExcludedBundleIDs)
        let selfPID = getpid()
        let excludedApps = content.applications.filter { app in
            app.processID == selfPID
                || LylaControlPrivacy.isExcludedApp(bundleID: app.bundleIdentifier, extraExcluded: Array(excluded))
        }

        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.showsCursor = false
        config.capturesAudio = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let bounds = LylaScreenRect(
            x: display.frame.origin.x,
            y: display.frame.origin.y,
            width: display.frame.width,
            height: display.frame.height
        )
        let scale = bounds.width > 0 ? Double(image.width) / bounds.width : 1.0
        return CapturedDisplay(image: image, bounds: bounds, scaleFactor: scale)
    }
}

/// Builds compact delta-only AX + OCR prompts for Tier-4 escalation into Yap's existing local
/// MLX language model (`LocalLLMModelChoice.gemma4_e2b`) and parses single-line DSL responses.
/// Every planned action MUST still pass `LylaSafetyGate` before execution.
enum LylaEscalationPlanner {
    static let systemPrompt = """
    You are LYLA, an on-device macOS computer-control planner.
    Respond with ONE compact action DSL line only — no prose, no markdown fences.
    Allowed commands:
      click #N
      click "Label"
      press cmd+k
      scroll down 6
      tile left
      open "AppName"
      menu "File > Export"
      stop
    Never type passwords or bypass confirmation prompts. If no safe control matches, output: stop
    """

    static func buildPrompt(
        request: String,
        snapshot: LylaControlSnapshot,
        previousSnapshot: LylaControlSnapshot?
    ) -> String {
        let digest = snapshot.deltaDigest(from: previousSnapshot)
        return """
        USER REQUEST: \(request)
        SCREEN:
        \(digest)
        ACTION:
        """
    }

    static func parseActions(from modelOutput: String, maxActions: Int = 2) -> [LylaControlAction] {
        var out: [LylaControlAction] = []
        for rawLine in modelOutput.components(separatedBy: .newlines) {
            guard out.count < maxActions else { break }
            if let action = LylaControlAction.parse(line: rawLine) {
                out.append(action)
            }
        }
        return out
    }
}
