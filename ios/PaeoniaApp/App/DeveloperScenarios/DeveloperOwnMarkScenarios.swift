#if DEBUG
  import Foundation
  import PencilKit
  import SwiftUI
  import UIKit

  /// The rows that show the mark this person drew for their pieces: in the You tab, with marks that are
  /// hard to show small, and in the game settings sheet with and without one.
  nonisolated extension DeveloperScenario {
    static let ownMark: [DeveloperScenario] =
      ownMarkTabs + [gamesSettings, gamesSettingsMark]
    static let ownMarkTabs: [DeveloperScenario] = [youTabMark, youTabMarkThin, youTabMarkFull, youTabMarkTiny]

    static let youTabMark = youTabWithMark("you-tab-mark", "own mark", "a heart drawn with the pen as it starts")
    static let youTabMarkThin = youTabWithMark("you-tab-mark-thin", "thin mark", "a star in the thinnest pen")
    static let youTabMarkFull = youTabWithMark(
      "you-tab-mark-full", "mark on the whole canvas", "thick lines out to every edge")
    static let youTabMarkTiny = youTabWithMark("you-tab-mark-tiny", "tiny mark", "a small cross in one corner")

    static let gamesSettings = DeveloperScenario(
      "games-settings", "Games · settings", "The game settings sheet, with no mark drawn", .games
    ) { DeveloperGamesSettingsScenarioView(scenario: $0) }
    static let gamesSettingsMark = DeveloperScenario(
      "games-settings-mark", "Games · settings, own mark", "The game settings sheet, with a mark drawn", .games
    ) { DeveloperGamesSettingsScenarioView(scenario: $0) }

    private static func youTabWithMark(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, "You tab · \(title)", "The real You tab with \(detail)", .settings) {
        DeveloperPairedScenarioHost(scenario: $0)
      }
    }
  }

  /// The settings sheet over an empty screen, once the games are read.
  private struct DeveloperGamesSettingsScenarioView: View {
    @State private var viewModel: GamesViewModel
    @State private var isReady = false

    init(scenario: DeveloperScenario) {
      _viewModel = State(
        initialValue: GamesViewModel(dependencies: DeveloperGamesScenarioFactory.dependencies(for: scenario))
      )
    }

    var body: some View {
      Color.paeoniaBackgroundPrimary
        .sheet(isPresented: $isReady) { GamesSettingsSheet(viewModel: viewModel) }
        .task {
          viewModel.configure(participants: DeveloperGamesFixture.participants)
          await viewModel.load()
          isReady = true
        }
    }
  }

  /// Marks on the square canvas every phone stores them on.
  nonisolated enum DeveloperOwnMarkFixture {
    private static let side = BoardMarkRenderer.canvasSide

    /// Alex's saved mark in a scenario about it. Nil leaves the phone without a copy.
    static func marks(for scenario: DeveloperScenario) -> RemoteBoardGameMarks? {
      drawing(for: scenario).map { drawing in
        RemoteBoardGameMarks(
          userID: DeveloperGamesFixture.me,
          mine: RemoteBoardGameMark(
            drawing: drawing.dataRepresentation().base64EncodedString(), updatedAt: DeveloperGamesFixture.now),
          partner: nil
        )
      }
    }

    private static func drawing(for scenario: DeveloperScenario) -> PKDrawing? {
      switch scenario {
      case .youTabMark, .gamesSettingsMark: heart
      case .youTabMarkThin: star
      case .youTabMarkFull: zigzag
      case .youTabMarkTiny: cross
      default: nil
      }
    }

    static var heart: PKDrawing {
      let points = (0...60).map { step -> CGPoint in
        let turn = 2 * Double.pi * Double(step) / 60
        let x = 16 * pow(sin(turn), 3)
        let y = 13 * cos(turn) - 5 * cos(2 * turn) - 2 * cos(3 * turn) - cos(4 * turn)
        return CGPoint(x: 118 + 4.5 * x, y: 120 - 4.5 * y)
      }
      return PKDrawing(strokes: [line(points, width: 9)])
    }

    static var star: PKDrawing {
      let points = (0...5).map { corner -> CGPoint in
        let turn = -Double.pi / 2 + 4 * Double.pi * Double(corner) / 5
        return CGPoint(x: 128 + 88 * cos(turn), y: 134 + 88 * sin(turn))
      }
      return PKDrawing(strokes: zip(points, points.dropFirst()).map { line(between: $0, $1, width: 1.5) })
    }

    static var zigzag: PKDrawing {
      let corners = [
        CGPoint(x: 8, y: 8), CGPoint(x: side - 8, y: 8), CGPoint(x: 8, y: side - 8), CGPoint(x: side - 8, y: side - 8),
      ]
      return PKDrawing(strokes: zip(corners, corners.dropFirst()).map { line(between: $0, $1, width: 18) })
    }

    static var cross: PKDrawing {
      PKDrawing(strokes: [
        line(between: CGPoint(x: 212, y: 30), CGPoint(x: 224, y: 42), width: 3),
        line(between: CGPoint(x: 224, y: 30), CGPoint(x: 212, y: 42), width: 3),
      ])
    }

    private static func line(between start: CGPoint, _ end: CGPoint, width: CGFloat) -> PKStroke {
      line(
        (0...12).map { step in
          let share = CGFloat(step) / 12
          return CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
        }, width: width)
    }

    private static func line(_ points: [CGPoint], width: CGFloat) -> PKStroke {
      let controlPoints = points.enumerated().map { index, point in
        PKStrokePoint(
          location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: width, height: width),
          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
        )
      }
      return PKStroke(
        ink: PKInk(.pen, color: .black),
        path: PKStrokePath(controlPoints: controlPoints, creationDate: DeveloperGamesFixture.now)
      )
    }
  }
#endif
