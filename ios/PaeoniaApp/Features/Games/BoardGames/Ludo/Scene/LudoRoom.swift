import Metal
import RealityKit
import UIKit

/// The room round the board: a cherry wood table in the evening with a linen runner, a
/// mug of hot chocolate for each of us, a plate of croissants and a small plant. The
/// table stands on a wool rug on a parquet floor, with two chairs at its sides and a
/// painted chest of drawers against the far wall.
/// The plant, the plate and the croissants are CC0 models from Poly Haven
/// (potted_plant_04, carved_wooden_plate, croissant), kept as geometry only
/// (`LudoPlant.usdz`, `LudoPlate.usdz`, `LudoCroissant.usdz`). Their materials are made
/// here from small pictures in the asset catalog. The mugs are made in code.
enum LudoRoom {
    /// The first room built, kept so the next board copies it instead of loading it again.
    private static var prototype: Entity?

    /// Builds the room concurrently. A prop that fails to load is left out.
    static func build() async -> Entity {
        if let prototype { return prototype.clone(recursive: true) }
        async let table = buildTableAndLegs()
        async let floor = buildFloor()
        async let walls = buildWalls()
        async let furniture = buildFurniture()
        async let runner = buildRunner()
        async let mugs = buildMugs()
        async let props = buildProps()

        let root = Entity()
        root.name = "ludoRoom"
        for child in await table { root.addChild(child) }
        for child in await floor { root.addChild(child) }
        for child in await walls { root.addChild(child) }
        for child in await furniture { root.addChild(child) }
        if let runner = await runner { root.addChild(runner) }
        for child in await mugs { root.addChild(child) }
        for child in await props { root.addChild(child) }
        prototype = root.clone(recursive: true)
        return root
    }

    /// Height of the table's top, at the bottom of the slab.
    static var tableTop: Float { -LudoSceneStyle.slabThickness - LudoSceneStyle.homeGlowLift }

    // MARK: Table

    /// Builds the tabletop, edge, and legs sharing one loaded cherry-wood material.
    private static func buildTableAndLegs() async -> [Entity] {
        let style = LudoSceneStyle.self
        let baseWood = await wood()
        var top = baseWood
        var edge = baseWood
        top.textureCoordinateTransform = .init(
            scale: SIMD2(style.tableWidth / style.tableGrainCells, style.tableDepth / style.tableGrainCells)
        )
        edge.textureCoordinateTransform = .init(
            scale: SIMD2(style.tableWidth / style.tableGrainCells, style.tableThickness / style.tableGrainCells)
        )
        let plane = MeshResource.generatePlane(
            width: style.tableWidth,
            depth: style.tableDepth,
            cornerRadius: style.tableCornerRadius
        )
        let surface = ModelEntity(mesh: plane, materials: [top])
        surface.position.y = tableTop
        surface.name = "ludoTable"

        let side = ModelEntity(
            mesh: .generateBox(
                width: style.tableWidth,
                height: style.tableThickness,
                depth: style.tableDepth,
                cornerRadius: style.tableCornerRadius
            ),
            materials: [edge]
        )
        // Its top lies a hair under the plane, so the two never flicker through each other.
        side.position.y = tableTop - style.tableThickness / 2 - 0.005
        side.name = "ludoTableEdge"

        var grain = baseWood
        let legHeight = style.tableHeight - style.tableThickness
        grain.textureCoordinateTransform = .init(
            scale: SIMD2(style.tableLegSide / style.tableGrainCells, legHeight / style.tableGrainCells)
        )
        let leg = MeshResource.generateBox(
            width: style.tableLegSide,
            height: legHeight,
            depth: style.tableLegSide,
            cornerRadius: 0.2
        )
        let reach = SIMD2(style.tableWidth, style.tableDepth) / 2 - style.tableLegInset - style.tableLegSide / 2
        var entities: [Entity] = [surface, side]
        for corner in [SIMD2<Float>(-1, -1), SIMD2(-1, 1), SIMD2(1, -1), SIMD2(1, 1)] {
            let spot = corner * reach
            let post = ModelEntity(mesh: leg, materials: [grain])
            post.position = SIMD3(spot.x, tableTop - style.tableThickness - legHeight / 2, spot.y)
            post.name = "ludoTableLeg"
            entities.append(post)
        }
        return entities
    }

    /// The cherry wood of the table, repeating instead of stretching. The room's color
    /// when its picture is missing.
    private static func wood() async -> PhysicallyBasedMaterial {
        let style = LudoSceneStyle.self
        async let colorTex = texture("LudoTableColor", .color)
        async let normalTex = texture("LudoTableNormal", .normal)
        async let roughTex = texture("LudoTableRoughness", .scalar)
        var material = PhysicallyBasedMaterial()
        if let color = await colorTex {
            material.baseColor = .init(tint: .white, texture: tiled(color))
        } else {
            material.baseColor = .init(tint: style.color(style.roomHex))
        }
        if let normal = await normalTex {
            material.normal = .init(texture: tiled(normal))
        }
        if let roughness = await roughTex {
            material.roughness = .init(scale: style.tableRoughness, texture: tiled(roughness))
        }
        return material
    }

    /// A linen runner along the table, under the board and the mugs, hanging over both ends.
    private static func buildRunner() async -> Entity? {
        let style = LudoSceneStyle.self
        async let runnerMeshData = Task.detached(priority: .userInitiated) {
            LudoMeshGeometry.runner()
        }.value
        async let detailTex = texture("LudoRunnerDetail", .raw)
        async let normalTex = texture("LudoRunnerNormal", .normal)
        async let roughTex = texture("LudoRunnerRoughness", .scalar)

        let data = await runnerMeshData
        var descriptor = LudoSceneBuilder.descriptor(data, name: "ludoRunner")
        // The weave's bumps need to know which way is across: always along x.
        descriptor.tangents = MeshBuffers.Tangents(Array(repeating: SIMD3(1, 0, 0), count: data.positions.count))
        guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return nil }
        let length = style.tableDepth + 2 * style.runnerDrop
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: style.color(style.runnerHex))
        if let detail = await detailTex {
            material.baseColor = .init(tint: style.color(style.runnerHex), texture: tiled(detail))
        }
        if let normal = await normalTex {
            material.normal = .init(texture: tiled(normal))
        }
        if let roughness = await roughTex {
            material.roughness = .init(scale: 1, texture: tiled(roughness))
        }
        material.textureCoordinateTransform = .init(
            scale: SIMD2(style.runnerWidth / style.runnerGrainCells, length / style.runnerGrainCells)
        )
        let runner = ModelEntity(mesh: mesh, materials: [material])
        runner.position.y = tableTop + style.runnerLift
        runner.name = "ludoRunner"
        return runner
    }

    // MARK: Props

    private static func buildProps() async -> [Entity] {
        let style = LudoSceneStyle.self
        async let plantProp = prop("LudoPlant")
        async let plateProp = prop("LudoPlate")
        async let croissantProp = prop("LudoCroissant")

        var entities: [Entity] = []
        if let plant = await plantProp {
            entities.append(placed(plant, at: style.plantPosition, turn: 0.8))
        }
        if let plate = await plateProp {
            entities.append(placed(plate, at: style.platePosition, turn: 0.3))
        }
        // Two croissants side by side on the plate, the second turned a little.
        if let croissant = await croissantProp {
            let turn: Float = 0.35
            let across = SIMD2(sin(turn), cos(turn)) * style.croissantSpacing
            let lift = style.croissantLift
            entities.append(placed(croissant.clone(recursive: true), at: style.platePosition + across, turn: turn, lift: lift))
            entities.append(placed(croissant, at: style.platePosition - across, turn: turn + 0.25, lift: lift))
        }
        return entities
    }

    /// Stands a prop on the table at (x, z) in cells, `lift` above it, turned round the
    /// vertical axis.
    static func placed(_ prop: Entity, at spot: SIMD2<Float>, turn: Float, lift: Float = 0) -> Entity {
        let holder = Entity()
        holder.position = SIMD3(spot.x, tableTop + LudoSceneStyle.runnerLift + lift, spot.y)
        holder.orientation = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0))
        holder.addChild(prop)
        return holder
    }

    /// Loads a prop's geometry and textures concurrently, stands it up (the models are Z-up),
    /// scales it from meters to cells, and applies its material. Nil when the file is missing.
    static func prop(_ name: String, shade: CGFloat = 1) async -> Entity? {
        async let loadedModel = try? await Entity(named: name)
        async let colorTex = texture(name + "Color", .color)
        async let normalTex = texture(name + "Normal", .normal)
        async let roughTex = texture(name + "Roughness", .scalar)
        guard let model = await loadedModel else { return nil }
        var material = PhysicallyBasedMaterial()
        if let color = await colorTex {
            material.baseColor = .init(tint: UIColor(white: shade, alpha: 1), texture: .init(color))
        }
        if let normal = await normalTex {
            material.normal = .init(texture: .init(normal))
        }
        if let roughness = await roughTex {
            material.roughness = .init(scale: 1, texture: .init(roughness))
        }
        material.metallic = .init(floatLiteral: 0)
        let finalMaterial = material
        func paint(_ entity: Entity) {
            if let model = entity as? ModelEntity { model.model?.materials = [finalMaterial] }
            for child in entity.children { paint(child) }
        }
        paint(model)
        model.orientation = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
        model.scale = SIMD3(repeating: LudoSceneStyle.cellsPerMeter)
        return model
    }

    static func texture(_ name: String, _ semantic: TextureResource.Semantic) async -> TextureResource? {
        let image: CGImage? = await Task.detached(priority: .userInitiated) {
            UIImage(named: name)?.cgImage
        }.value
        guard let image else { return nil }
        return try? await TextureResource(image: image, options: .init(semantic: semantic))
    }

    /// A texture that repeats across the table instead of stretching once over it.
    static func tiled(_ texture: TextureResource) -> MaterialParameters.Texture {
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .repeat
        sampler.tAddressMode = .repeat
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        sampler.maxAnisotropy = 8
        return MaterialParameters.Texture(texture, sampler: .init(sampler))
    }
}
