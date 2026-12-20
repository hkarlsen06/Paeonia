import RealityKit
import SwiftUI
import UIKit

/// The pieces of the scene the stage keeps hold of.
struct LudoSceneParts {
    let root: Entity
    let pawns: [LudoPawnNode]
    let die: LudoDieNode
    /// The glow over each player's half of the middle, by `player.rawValue - 1`.
    let homeGlows: [ModelEntity]
    /// The pieces that take the players' colors, so a new pick can paint them again.
    let paint: LudoPaintTargets
}

/// The board pieces that change color when a player picks another one.
struct LudoPaintTargets {
    var boardTop: ModelEntity?
    /// By player (`player.rawValue - 1`): the glow over that player's half of the middle.
    var homeGlows: [ModelEntity] = []
}

/// Builds the board, the pawns, the die and the lights. The board is one slab with
/// its layout painted and carved on the top, so the scene has about 40 entities.
enum LudoSceneBuilder {
    static func build(
        viewer: BoardPlayer,
        styles: BoardPieceStyles,
        colors playerColors: LudoColorPair
    ) async -> LudoSceneParts {
        let colors = CornerColors(viewer: viewer, colors: playerColors)
        // Start every independent heavy load in parallel: glaze surfaces, 3D room assets,
        // painted board top textures, pawn cap textures, and procedural mesh geometry off the main thread.
        async let surfaces: Void = LudoSurfaces.load()
        async let builtRoom = LudoRoom.build()
        async let boardTextures = boardTopTextures(viewer: viewer, colors: colors)
        async let capOneTex = LudoMarkPicture.texture(style: styles[.one], pawnColor: colors.pawnColor(of: .one))
        async let capTwoTex = LudoMarkPicture.texture(style: styles[.two], pawnColor: colors.pawnColor(of: .two))
        async let preparedMeshes = Task.detached(priority: .userInitiated) {
            PrecomputedMeshes.build()
        }.value

        await surfaces
        let root = Entity()
        root.name = "ludoScene"
        let meshes = await preparedMeshes
        var paint = LudoPaintTargets()
        addSlab(to: root, meshData: meshes.slabSides)
        paint.homeGlows = addHomeGlows(to: root, viewer: viewer, colors: colors, meshData: meshes.homeHalf)
        addLights(to: root)
        let boardMat = makeBoardTopMaterial(from: await boardTextures)
        paint.boardTop = addBoardTop(to: root, material: boardMat, meshData: meshes.slabTop)
        root.addChild(await builtRoom)

        let capMaterials = makeCapMaterials(textures: [await capOneTex, await capTwoTex], colors: colors)
        let die = LudoDieNode(startsOnNearTray: true, heartMeshData: meshes.heart)
        root.addChild(die.root)
        let pawns = makePawns(
            colors: colors,
            capMaterials: capMaterials,
            pawnData: meshes.pawn,
            discData: meshes.disc
        )
        for pawn in pawns { root.addChild(pawn.root) }
        return LudoSceneParts(
            root: root,
            pawns: pawns,
            die: die,
            homeGlows: paint.homeGlows,
            paint: paint
        )
    }

    private nonisolated struct PrecomputedMeshes: Sendable {
        let slabSides: LudoMeshData
        let slabTop: LudoMeshData
        let homeHalf: LudoMeshData
        let pawn: LudoMeshData
        let disc: LudoMeshData
        let heart: LudoMeshData

        static func build() -> Self {
            let style = LudoSceneStyle.self
            return Self(
                slabSides: LudoMeshGeometry.slabSides(
                    half: LudoWorld.halfSlab,
                    cornerRadius: style.slabCornerRadius,
                    edge: style.slabEdgeRadius,
                    thickness: style.slabThickness
                ),
                slabTop: LudoMeshGeometry.slabTop(
                    half: LudoWorld.halfSlab,
                    cornerRadius: style.slabCornerRadius,
                    edge: style.slabEdgeRadius,
                    pictureHalf: LudoBoardArt.half
                ),
                homeHalf: LudoMeshGeometry.homeHalf(),
                pawn: LudoMeshGeometry.pawn(),
                disc: LudoMeshGeometry.disc(
                    radius: style.pawnTopRadius,
                    segments: style.turnedSegments,
                    flipsVertically: style.flipsMarkVertically
                ),
                heart: LudoMeshGeometry.heart()
            )
        }
    }

    /// The picture material for each player's pawn tops, made from their marks concurrently.
    static func makeCapMaterials(
        styles: BoardPieceStyles,
        colors: CornerColors
    ) async -> [PhysicallyBasedMaterial] {
        async let texOne = LudoMarkPicture.texture(style: styles[.one], pawnColor: colors.pawnColor(of: .one))
        async let texTwo = LudoMarkPicture.texture(style: styles[.two], pawnColor: colors.pawnColor(of: .two))
        return makeCapMaterials(textures: [await texOne, await texTwo], colors: colors)
    }

    private static func makeCapMaterials(
        textures: [TextureResource?],
        colors: CornerColors
    ) -> [PhysicallyBasedMaterial] {
        let pawnColors = [colors.pawnColor(of: .one), colors.pawnColor(of: .two)]
        return zip(pawnColors, textures).map { color, texture in
            if let texture {
                return LudoMaterials.picture(texture)
            }
            let shade = color.ludoDarkened(1 - LudoSceneStyle.markBackgroundShade)
            return LudoMaterials.satin(shade, finish: .smoothGlaze)
        }
    }

    // MARK: Colors

    /// The four corner colors of the board for one viewer. The two players have
    /// the colors they picked. The two colors nobody picked fill the empty
    /// corners, the first one at the top left and the second at the bottom right.
    struct CornerColors {
        let viewer: BoardPlayer
        let mine: UIColor
        let partner: UIColor
        let topLeftEmpty: UIColor
        let bottomRightEmpty: UIColor

        init(viewer: BoardPlayer, colors: LudoColorPair) {
            self.viewer = viewer
            mine = colors.mine.uiColor
            partner = colors.partner.uiColor
            let unused = colors.unused
            topLeftEmpty = unused[0].uiColor
            bottomRightEmpty = unused[1].uiColor
        }

        func color(ofCorner corner: Int) -> UIColor {
            switch LudoBoardGeometry.role(ofCorner: corner, viewer: viewer) {
            case .mine: mine
            case .partner: partner
            case .gold: topLeftEmpty
            case .sky: bottomRightEmpty
            }
        }

        func pawnColor(of player: BoardPlayer) -> UIColor {
            color(ofCorner: LudoBoardGeometry.corner(of: player))
        }
    }

    // MARK: Board

    /// The colors the board top is painted in, for one viewer.
    static func palette(
        viewer: BoardPlayer,
        colors: CornerColors,
        loadImages: Bool = true
    ) -> LudoBoardArt.Palette {
        let corners = (0..<4).map { corner in
            let color = colors.color(ofCorner: corner)
            let light = color.ludoLightened(LudoSceneStyle.yardLightening)
            let role = LudoBoardGeometry.role(ofCorner: corner, viewer: viewer)
            // Only the two players' yards hold pawns, so the two empty corners get no spots.
            let plays = role == .mine || role == .partner
            return LudoBoardArt.Corner(
                color: color.cgColor,
                light: light.cgColor,
                spot: plays ? light.ludoDarkened(LudoSceneStyle.slotDarkening).cgColor : nil
            )
        }
        return LudoBoardArt.Palette(
            base: LudoSceneStyle.color(LudoSceneStyle.slabHex).cgColor,
            track: LudoSceneStyle.color(LudoSceneStyle.trackTileHex).cgColor,
            corners: corners,
            homeNear: colors.mine.cgColor,
            homeFar: colors.partner.cgColor,
            peony: loadImages ? UIImage(named: LudoSceneStyle.peonyAsset)?.cgImage : nil,
            grain: loadImages ? UIImage(named: "LudoGlazeDetail")?.cgImage : nil
        )
    }

    /// The grooves' bump texture, made once. It is the same for every board.
    private static var bumps: TextureResource?

    /// The glazed material of the painted board top. The painting runs off the main actor.
    static func boardTopMaterial(viewer: BoardPlayer, colors: CornerColors) async -> PhysicallyBasedMaterial? {
        makeBoardTopMaterial(from: await boardTopTextures(viewer: viewer, colors: colors))
    }

    private static func boardTopTextures(
        viewer: BoardPlayer,
        colors: CornerColors
    ) async -> (color: TextureResource, bumps: TextureResource?)? {
        let basePalette = palette(viewer: viewer, colors: colors, loadImages: false)
        let makesBumps = bumps == nil
        let pictures = await Task.detached(priority: .userInitiated) {
            let fullPalette = LudoBoardArt.Palette(
                base: basePalette.base,
                track: basePalette.track,
                corners: basePalette.corners,
                homeNear: basePalette.homeNear,
                homeFar: basePalette.homeFar,
                peony: UIImage(named: LudoSceneStyle.peonyAsset)?.cgImage,
                grain: UIImage(named: "LudoGlazeDetail")?.cgImage
            )
            return LudoBoardArt.paint(viewer: viewer, palette: fullPalette, makesBumps: makesBumps)
        }.value
        guard let pictures else { return nil }
        let bumpPicture = makesBumps ? pictures.bumps : nil
        async let colorTex = try? await TextureResource(image: pictures.color, options: .init(semantic: .color))
        async let bumpTex: TextureResource? = if let bumpPicture {
            try? await TextureResource(image: bumpPicture, options: .init(semantic: .normal))
        } else {
            nil
        }
        guard let color = await colorTex else { return nil }
        if bumps == nil, let loadedBumps = await bumpTex {
            bumps = loadedBumps
        }
        return (color: color, bumps: bumps)
    }

    private static func makeBoardTopMaterial(
        from textures: (color: TextureResource, bumps: TextureResource?)?
    ) -> PhysicallyBasedMaterial? {
        guard let textures else { return nil }
        var material = LudoMaterials.satin(.white, finish: .plain)
        material.baseColor = .init(tint: .white, texture: .init(textures.color))
        if let bumps = textures.bumps { material.normal = .init(texture: .init(bumps)) }
        return material
    }

    /// The glow over one player's half of the middle.
    static func homeGlowMaterial(_ color: UIColor) -> PhysicallyBasedMaterial {
        LudoMaterials.glowing(color, showsBothSides: true, finish: .plain)
    }

    /// Paints the glows of the middle in new colors, such as when a player picks another one.
    static func repaintGlows(_ paint: LudoPaintTargets, colors: CornerColors) {
        for (index, player) in [BoardPlayer.one, .two].enumerated() where index < paint.homeGlows.count {
            paint.homeGlows[index].model?.materials = [homeGlowMaterial(colors.pawnColor(of: player))]
        }
    }

    // MARK: Pawns

    private static var cachedPawnBodyMesh: MeshResource?
    private static var cachedPawnCapMesh: MeshResource?

    private static func makePawns(
        colors: CornerColors,
        capMaterials: [PhysicallyBasedMaterial],
        pawnData: LudoMeshData,
        discData: LudoMeshData
    ) -> [LudoPawnNode] {
        let bodyMesh = cachedPawnBodyMesh
            ?? (try? MeshResource.generate(from: [descriptor(pawnData, name: "ludoPawn")]))
        let capMesh = cachedPawnCapMesh
            ?? (try? MeshResource.generate(from: [descriptor(discData, name: "ludoPawnTop")]))
        guard let bodyMesh, let capMesh else { return [] }
        cachedPawnBodyMesh = bodyMesh
        cachedPawnCapMesh = capMesh
        return (0..<(LudoBoard.pawnsPerPlayer * 2)).map { index in
            let player: BoardPlayer = index < LudoBoard.pawnsPerPlayer ? .one : .two
            return LudoPawnNode(
                index: index,
                player: player,
                bodyMesh: bodyMesh,
                capMesh: capMesh,
                color: colors.pawnColor(of: player),
                capMaterial: capMaterials[player.rawValue - 1]
            )
        }
    }

    /// RealityKit's description of a mesh made by `LudoMeshGeometry`.
    static func descriptor(_ data: LudoMeshData, name: String) -> MeshDescriptor {
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffers.Positions(data.positions)
        descriptor.normals = MeshBuffers.Normals(data.normals)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(data.uvs)
        descriptor.primitives = .triangles(data.indices)
        return descriptor
    }
}
