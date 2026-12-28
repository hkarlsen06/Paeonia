import SwiftUI

extension View {
    /// Covers the photos of the memory's screen until the moment has brought the first one there.
    func memoryMomentPhoto(_ moment: MemoryMoment, memoryID: UUID) -> some View {
        modifier(MemoryMomentPhotoPlace(moment: moment, memoryID: memoryID))
    }

    /// Hides the words of a memory without a photo until the moment has brought them. `isNote` is for the person's
    /// note, and the rest is the header.
    func memoryMomentWords(_ moment: MemoryMoment, memoryID: UUID, isNote: Bool = false) -> some View {
        modifier(MemoryMomentWordsPlace(moment: moment, memoryID: memoryID, isNote: isNote))
    }
}

private extension MemoryMoment {
    func run(for memoryID: UUID) -> MemoryMomentRun? {
        run?.memory.memoryID == memoryID ? run : nil
    }
}

/// The screen's own photos load and stand still under the cover, so they are ready when it leaves.
private struct MemoryMomentPhotoPlace: ViewModifier {
    let moment: MemoryMoment
    let memoryID: UUID

    func body(content: Content) -> some View {
        let run = moment.run(for: memoryID)
        content
            .overlay {
                if let run, run.hasPhoto, !run.hasArrived {
                    GeometryReader { place in
                        cover(run, size: place.size)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                run.photoFrame = frame
                            }
                    }
                }
            }
            // The person went somewhere else before it was over.
            .onDisappear { if moment.run(for: memoryID) != nil { moment.finish() } }
    }

    @ViewBuilder
    private func cover(_ run: MemoryMomentRun, size: CGSize) -> some View {
        if run.reduceMotion {
            PaeoniaPaper(cornerRadius: 0)
        } else if run.style == .develop {
            MemoryDevelopingPhoto(run: run, size: size)
        } else {
            Color.paeoniaBackgroundPrimary
        }
    }
}

private struct MemoryMomentWordsPlace: ViewModifier {
    let moment: MemoryMoment
    let memoryID: UUID
    let isNote: Bool

    func body(content: Content) -> some View {
        if let run = moment.run(for: memoryID), !run.hasPhoto {
            words(content, run)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if isNote { run.noteFrame = frame } else { run.headerFrame = frame }
                }
                .onDisappear { if moment.run === run { moment.finish() } }
        } else {
            content
        }
    }

    @ViewBuilder
    private func words(_ content: Content, _ run: MemoryMomentRun) -> some View {
        if run.style == .develop, !run.reduceMotion {
            TimelineView(.animation) { timeline in
                let time = run.time(at: timeline.date)
                content
                    .mask { ink(run, time, part: 0) }
                    .overlay {
                        // The reaction button at the end of the title is no word.
                        ink(run, time, part: 1).padding(.trailing, isNote ? 0 : 48).mask { content }
                            .accessibilityHidden(true)
                    }
            }
        } else {
            content.opacity(run.hasArrived ? 1 : 0)
        }
    }

    private func ink(_ run: MemoryMomentRun, _ time: TimeInterval, part: Double) -> some View {
        let all = run.wordsFrame, own = isNote ? run.noteFrame : run.headerFrame
        return Color.white.colorEffect(ShaderLibrary.memoryInk(
            .float2(own.minX - all.minX, own.minY - all.minY), .float2(max(all.width, 1), max(all.height, 1)),
            .float(MemoryMomentScore.share(time, of: MemoryMomentScore.Develop.words)),
            .color(PaeoniaPalette.pink), .color(PaeoniaPalette.lavender), .float(part)
        ))
    }
}
