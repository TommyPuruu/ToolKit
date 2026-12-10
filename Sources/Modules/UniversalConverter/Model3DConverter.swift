import AppKit
import Foundation
import ModelIO
import SceneKit
import SceneKit.ModelIO
import simd

/// Model I/O handles OBJ/STL/PLY/USD(Z); glTF/GLB and 3MF are read/written natively here.
/// PNG previews are rendered off-screen by SceneKit (Metal).
struct Model3DConverter: ConverterEngineProtocol {
    let id = "native.model3d"
    let displayName = "Model I/O + SceneKit (nativo)"

    private static let readable = ["obj", "stl", "ply", "usdz", "glb", "gltf", "3mf"]
    private static let writable = ["obj", "stl", "ply", "usdz", "glb", "gltf", "3mf", "model-preview"]

    func outputs(for input: FileFormat) -> [String] {
        Self.readable.contains(input.id) ? Self.writable : []
    }

    func convert(_ job: ConversionJob) async throws -> [URL] {
        let mesh = try Self.load(job.input, format: job.inputFormat.id)
        let url = job.outputURL()
        switch job.output.id {
        case "glb", "gltf":
            try GLTFCodec.write(mesh, to: url, binary: job.output.id == "glb")
        case "3mf":
            try ThreeMFCodec.write(mesh, to: url)
        case "model-preview":
            try await Self.renderPreview(mesh, to: url, size: job.options.maxPixelSize ?? 1600)
        case "usdz":
            // Model I/O cannot write USDZ; SceneKit packages it (aligned, uncompressed) natively.
            let scene = SCNScene(mdlAsset: mesh.asset())
            guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
                throw ConversionError.failed("Esportazione USDZ non riuscita")
            }
        default:
            let asset = mesh.asset()
            guard MDLAsset.canExportFileExtension(job.output.id) else { throw ConversionError.unsupported(job.output.name) }
            try asset.export(to: url)
        }
        return [url]
    }

    static func load(_ url: URL, format: String) throws -> TriangleMesh {
        switch format {
        case "glb", "gltf": return try GLTFCodec.read(url)
        case "3mf": return try ThreeMFCodec.read(url)
        default:
            let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil, preserveTopology: false, error: nil)
            return try TriangleMesh(asset: asset)
        }
    }

    @MainActor
    static func renderPreview(_ mesh: TriangleMesh, to url: URL, size: Int) throws {
        let scene = SCNScene(mdlAsset: mesh.asset())
        let (minB, maxB) = mesh.bounds
        let center = (minB + maxB) / 2
        let radius = max(simd_length(maxB - minB) / 2, 0.001)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zFar = Double(radius * 20)
        camera.position = SCNVector3(center.x + radius * 1.6, center.y + radius * 1.2, center.z + radius * 2.2)
        camera.look(at: SCNVector3(center.x, center.y, center.z))
        scene.rootNode.addChildNode(camera)
        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.eulerAngles = SCNVector3(-0.8, 0.6, 0)
        scene.rootNode.addChildNode(light)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 400
        scene.rootNode.addChildNode(ambient)
        scene.background.contents = NSColor(white: 0.96, alpha: 1)

        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = true
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: size, height: size), antialiasingMode: .multisampling4X)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { throw ConversionError.failed("Render non riuscito") }
        try png.write(to: url)
    }
}

/// Flattened triangle soup used as the interchange representation between all 3D formats.
struct TriangleMesh: Sendable {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    init(positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], indices: [UInt32]) {
        self.positions = positions
        self.normals = normals
        self.indices = indices
    }

    init(asset: MDLAsset) throws {
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        guard !meshes.isEmpty else { throw ConversionError.failed("Nessuna geometria nel modello") }
        for mesh in meshes {
            if mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal) == nil {
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
            }
            let base = UInt32(positions.count)
            guard let pos = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            let nrm = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
            for i in 0..<mesh.vertexCount {
                let p = pos.dataStart.advanced(by: i * pos.stride).assumingMemoryBound(to: Float.self)
                positions.append(SIMD3(p[0], p[1], p[2]))
                if let nrm {
                    let n = nrm.dataStart.advanced(by: i * nrm.stride).assumingMemoryBound(to: Float.self)
                    normals.append(SIMD3(n[0], n[1], n[2]))
                }
            }
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                let buffer = submesh.indexBuffer(asIndexType: .uInt32).map()
                let pointer = buffer.bytes.assumingMemoryBound(to: UInt32.self)
                switch submesh.geometryType {
                case .triangles:
                    for i in 0..<submesh.indexCount { indices.append(base + pointer[i]) }
                case .triangleStrips:
                    for i in 2..<max(2, submesh.indexCount) {
                        let (a, b, c) = (pointer[i - 2], pointer[i - 1], pointer[i])
                        indices += i % 2 == 0 ? [base + a, base + b, base + c] : [base + b, base + a, base + c]
                    }
                default: continue
                }
            }
        }
        if normals.count != positions.count { normals = [] }
    }

    var bounds: (SIMD3<Float>, SIMD3<Float>) {
        guard let first = positions.first else { return (.zero, .zero) }
        return positions.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }

    func asset() -> MDLAsset {
        let allocator = MDLMeshBufferDataAllocator()
        var interleaved: [Float] = []
        interleaved.reserveCapacity(positions.count * 6)
        let computed = normals.isEmpty ? computeNormals() : normals
        for (p, n) in zip(positions, computed) { interleaved += [p.x, p.y, p.z, n.x, n.y, n.z] }
        let vertexBuffer = allocator.newBuffer(with: interleaved.withUnsafeBytes { Data($0) }, type: .vertex)
        let indexBuffer = allocator.newBuffer(with: indices.withUnsafeBytes { Data($0) }, type: .index)
        let submesh = MDLSubmesh(indexBuffer: indexBuffer, indexCount: indices.count, indexType: .uInt32,
                                 geometryType: .triangles, material: MDLMaterial(name: "default", scatteringFunction: MDLPhysicallyPlausibleScatteringFunction()))
        let descriptor = MDLVertexDescriptor()
        descriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        descriptor.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        descriptor.layouts[0] = MDLVertexBufferLayout(stride: 24)
        let mesh = MDLMesh(vertexBuffer: vertexBuffer, vertexCount: positions.count, descriptor: descriptor, submeshes: [submesh])
        let asset = MDLAsset(bufferAllocator: allocator)
        asset.add(mesh)
        return asset
    }

    func computeNormals() -> [SIMD3<Float>] {
        var result = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let (a, b, c) = (Int(indices[t]), Int(indices[t + 1]), Int(indices[t + 2]))
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            let n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            result[a] += n; result[b] += n; result[c] += n
        }
        return result.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0, 0, 1) }
    }
}

// MARK: - glTF 2.0 / GLB

enum GLTFCodec {
    static func write(_ mesh: TriangleMesh, to url: URL, binary: Bool) throws {
        var buffer = Data()
        let normals = mesh.normals.isEmpty ? mesh.computeNormals() : mesh.normals
        mesh.positions.forEach { p in withUnsafeBytes(of: p.x) { buffer.append(contentsOf: $0) }; withUnsafeBytes(of: p.y) { buffer.append(contentsOf: $0) }; withUnsafeBytes(of: p.z) { buffer.append(contentsOf: $0) } }
        let normalOffset = buffer.count
        normals.forEach { n in withUnsafeBytes(of: n.x) { buffer.append(contentsOf: $0) }; withUnsafeBytes(of: n.y) { buffer.append(contentsOf: $0) }; withUnsafeBytes(of: n.z) { buffer.append(contentsOf: $0) } }
        let indexOffset = buffer.count
        mesh.indices.forEach { i in withUnsafeBytes(of: i) { buffer.append(contentsOf: $0) } }
        while buffer.count % 4 != 0 { buffer.append(0) }
        let (minB, maxB) = mesh.bounds
        let uri = binary ? "" : ",\"uri\":\"data:application/octet-stream;base64,\(buffer.base64EncodedString())\""
        let json = """
        {"asset":{"version":"2.0","generator":"ToolKit"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],\
        "meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1},"indices":2,"mode":4}]}],\
        "buffers":[{"byteLength":\(buffer.count)\(uri)}],\
        "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":\(normalOffset),"target":34962},\
        {"buffer":0,"byteOffset":\(normalOffset),"byteLength":\(indexOffset - normalOffset),"target":34962},\
        {"buffer":0,"byteOffset":\(indexOffset),"byteLength":\(mesh.indices.count * 4),"target":34963}],\
        "accessors":[{"bufferView":0,"componentType":5126,"count":\(mesh.positions.count),"type":"VEC3","min":[\(minB.x),\(minB.y),\(minB.z)],"max":[\(maxB.x),\(maxB.y),\(maxB.z)]},\
        {"bufferView":1,"componentType":5126,"count":\(normals.count),"type":"VEC3"},\
        {"bufferView":2,"componentType":5125,"count":\(mesh.indices.count),"type":"SCALAR"}]}
        """
        guard binary else { try json.write(to: url, atomically: true, encoding: .utf8); return }
        var jsonData = Data(json.utf8)
        while jsonData.count % 4 != 0 { jsonData.append(0x20) }
        var glb = Data()
        glb.appendLE(UInt32(0x4654_6C67)); glb.appendLE(UInt32(2))
        glb.appendLE(UInt32(12 + 8 + jsonData.count + 8 + buffer.count))
        glb.appendLE(UInt32(jsonData.count)); glb.appendLE(UInt32(0x4E4F_534A)); glb.append(jsonData)
        glb.appendLE(UInt32(buffer.count)); glb.appendLE(UInt32(0x004E_4942)); glb.append(buffer)
        try glb.write(to: url, options: .atomic)
    }

    static func read(_ url: URL) throws -> TriangleMesh {
        let data = try Data(contentsOf: url)
        var jsonData = data
        var binChunk: Data?
        if data.uint32LE(at: 0) == 0x4654_6C67 {
            let jsonLength = Int(data.uint32LE(at: 12))
            jsonData = data.subdata(in: 20..<20 + jsonLength)
            let binStart = 20 + jsonLength
            if binStart + 8 <= data.count {
                let binLength = Int(data.uint32LE(at: binStart))
                binChunk = data.subdata(in: binStart + 8..<min(data.count, binStart + 8 + binLength))
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { throw ConversionError.failed("glTF non valido") }
        let buffers: [Data] = try (json["buffers"] as? [[String: Any]] ?? []).map { buffer in
            if let uri = buffer["uri"] as? String {
                if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",") { return Data(base64Encoded: String(uri[uri.index(after: comma)...])) ?? Data() }
                return try Data(contentsOf: url.deletingLastPathComponent().appending(path: uri.removingPercentEncoding ?? uri))
            }
            return binChunk ?? Data()
        }
        let views = json["bufferViews"] as? [[String: Any]] ?? []
        let accessors = json["accessors"] as? [[String: Any]] ?? []

        func accessorData(_ index: Int) -> (Data, Int, Int, Int)? {   // data, count, componentType, components
            guard index < accessors.count, let viewIndex = accessors[index]["bufferView"] as? Int, viewIndex < views.count else { return nil }
            let accessor = accessors[index], view = views[viewIndex]
            let buffer = buffers[(view["buffer"] as? Int) ?? 0]
            let start = ((view["byteOffset"] as? Int) ?? 0) + ((accessor["byteOffset"] as? Int) ?? 0)
            let components = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4][accessor["type"] as? String ?? "SCALAR"] ?? 1
            let type = accessor["componentType"] as? Int ?? 5126
            let size = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][type] ?? 4
            let stride = (view["byteStride"] as? Int) ?? components * size
            let count = accessor["count"] as? Int ?? 0
            guard start + max(0, count - 1) * stride + components * size <= buffer.count else { return nil }
            var packed = Data(capacity: count * components * size)
            for i in 0..<count {
                packed.append(buffer.subdata(in: (start + i * stride)..<(start + i * stride + components * size)))
            }
            return (packed, count, type, components)
        }

        var mesh = TriangleMesh(positions: [], indices: [])
        for meshDef in json["meshes"] as? [[String: Any]] ?? [] {
            for primitive in meshDef["primitives"] as? [[String: Any]] ?? [] {
                guard let attributes = primitive["attributes"] as? [String: Int], let posIndex = attributes["POSITION"],
                      let (posData, count, _, _) = accessorData(posIndex) else { continue }
                let base = UInt32(mesh.positions.count)
                posData.withUnsafeBytes { raw in
                    let floats = raw.bindMemory(to: Float.self)
                    for i in 0..<count { mesh.positions.append(SIMD3(floats[i * 3], floats[i * 3 + 1], floats[i * 3 + 2])) }
                }
                if let indexAccessor = primitive["indices"] as? Int, let (indexData, indexCount, type, _) = accessorData(indexAccessor) {
                    indexData.withUnsafeBytes { raw in
                        for i in 0..<indexCount {
                            switch type {
                            case 5121: mesh.indices.append(base + UInt32(raw.load(fromByteOffset: i, as: UInt8.self)))
                            case 5123: mesh.indices.append(base + UInt32(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
                            default: mesh.indices.append(base + raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                            }
                        }
                    }
                } else {
                    mesh.indices += (0..<UInt32(count)).map { base + $0 }
                }
            }
        }
        guard !mesh.positions.isEmpty else { throw ConversionError.failed("Il glTF non contiene geometria") }
        return mesh
    }
}

// MARK: - 3MF

enum ThreeMFCodec {
    private final class ModelParser: NSObject, XMLParserDelegate {
        var mesh = TriangleMesh(positions: [], indices: [])
        private var base: UInt32 = 0
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name.components(separatedBy: ":").last {
            case "mesh": base = UInt32(mesh.positions.count)
            case "vertex":
                mesh.positions.append(SIMD3(Float(attributes["x"] ?? "") ?? 0, Float(attributes["y"] ?? "") ?? 0, Float(attributes["z"] ?? "") ?? 0))
            case "triangle":
                mesh.indices += [attributes["v1"], attributes["v2"], attributes["v3"]].map { base + (UInt32($0 ?? "") ?? 0) }
            default: break
            }
        }
    }

    static func read(_ url: URL) throws -> TriangleMesh {
        let zip = try ZipReader(url: url)
        guard let entry = zip.entries.first(where: { $0.name.lowercased().hasSuffix(".model") }) else { throw ConversionError.failed("3MF senza modello") }
        let parser = XMLParser(data: try zip.extract(entry))
        let delegate = ModelParser()
        parser.delegate = delegate
        guard parser.parse(), !delegate.mesh.positions.isEmpty else { throw ConversionError.failed("3MF non valido") }
        return delegate.mesh
    }

    static func write(_ mesh: TriangleMesh, to url: URL) throws {
        var zip = ZipWriter()
        try zip.add(name: "[Content_Types].xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>
        """.utf8))
        try zip.add(name: "_rels/.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
        """.utf8))
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><model unit=\"millimeter\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\"><resources><object id=\"1\" type=\"model\"><mesh><vertices>"
        for p in mesh.positions { xml += "<vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>" }
        xml += "</vertices><triangles>"
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            xml += "<triangle v1=\"\(mesh.indices[t])\" v2=\"\(mesh.indices[t + 1])\" v3=\"\(mesh.indices[t + 2])\"/>"
        }
        xml += "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>"
        try zip.add(name: "3D/3dmodel.model", data: Data(xml.utf8))
        try zip.finish().write(to: url, options: .atomic)
    }
}
