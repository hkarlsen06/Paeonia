import RealityKit
import UIKit

/// The floor under the table: herringbone parquet with a cream wool rug, both dim so they
/// do not pull the eye from the board. Both textures are CC0 from Poly Haven
/// (herringbone_parquet, curly_teddy_natural).
extension LudoRoom {
    static var floorHeight: Float { tableTop - LudoSceneStyle.tableHeight }

    static func buildFloor() async -> [Entity] {
        let style = LudoSceneStyle.self
        async let floorEntity = surface(
            "LudoFloor",
            size: SIMD2(repeating: style.floorSize),
            grain: style.floorGrainCells,
            cornerRadius: 0,
            shade: style.floorShade
        )
        async let rugEntity = surface(
            "LudoRug",
            size: SIMD2(style.rugWidth, style.rugDepth),
            grain: style.rugGrainCells,
            cornerRadius: style.rugCornerRadius,
            shade: style.rugShade,
            isMatte: true
        )
        let floor = await floorEntity
        floor.position.y = floorHeight
        floor.name = "ludoFloor"

        let rug = await rugEntity
        rug.position.y = floorHeight + style.rugLift
        rug.name = "ludoRug"
        return [floor, rug]
    }

    /// A flat textured surface `size` across and deep from the pictures named after
    /// `name`, repeating every `grain` cells and darkened by `shade`. A matte surface
    /// has no gloss and no bumps: the rug's wool glittered like foil seen from low.
    private static func surface(
        _ name: String,
        size: SIMD2<Float>,
        grain: Float,
        cornerRadius: Float,
        shade: CGFloat,
        isMatte: Bool = false
    ) async -> ModelEntity {
        async let colorTex = texture(name + "Color", .color)
        async let normalTex: TextureResource? = isMatte ? nil : await texture(name + "Normal", .normal)
        async let roughTex: TextureResource? = isMatte ? nil : await texture(name + "Roughness", .scalar)

        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: LudoSceneStyle.color(LudoSceneStyle.roomHex))
        if let color = await colorTex {
            material.baseColor = .init(tint: UIColor(white: shade, alpha: 1), texture: tiled(color))
        }
        if isMatte {
            material.roughness = .init(floatLiteral: 1)
            material.specular = .init(floatLiteral: 0.1)
        } else {
            if let normal = await normalTex {
                material.normal = .init(texture: tiled(normal))
            }
            if let roughness = await roughTex {
                material.roughness = .init(scale: 1, texture: tiled(roughness))
            }
        }
        material.metallic = .init(floatLiteral: 0)
        material.textureCoordinateTransform = .init(scale: size / grain)
        let mesh = MeshResource.generatePlane(width: size.x, depth: size.y, cornerRadius: cornerRadius)
        return ModelEntity(mesh: mesh, materials: [material])
    }
}
