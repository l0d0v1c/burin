// Offscreen preview renderer (SceneKit), used for the README images.
// Not part of Burin: Burin has no renderer before lot 3.
// Build: swiftc -O scripts/render.swift -o tmp/render

import SceneKit
import AppKit
// usage: render in.usdz out.png dirX dirY dirZ [zoom] [tx ty tz]   (Y up, metres)
let a = CommandLine.arguments
let scene = try SCNScene(url: URL(fileURLWithPath: a[1]))
scene.rootNode.enumerateHierarchy { n, _ in
    for m in n.geometry?.materials ?? [] {
        if ProcessInfo.processInfo.environment["TINT"] != nil {
            m.diffuse.contents = NSColor(srgbRed: 0.62, green: 0.68, blue: 0.75, alpha: 1)
            m.lightingModel = .physicallyBased; m.metalness.contents = 0.6; m.roughness.contents = 0.35
        }
    }
}
let (lo, hi) = scene.rootNode.boundingBox
var target = SCNVector3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2)
if a.count > 9 { target = SCNVector3(Float(a[7])!, Float(a[8])!, Float(a[9])!) }
let radius = Float(simd_length(SIMD3<Float>(Float(hi.x - lo.x), Float(hi.y - lo.y), Float(hi.z - lo.z)))) / 2
let zoom = a.count > 6 ? Float(a[6])! : 1
var d = SIMD3<Float>(Float(a[3])!, Float(a[4])!, Float(a[5])!); d = simd_normalize(d)
let fov: Float = 35
let dist = radius / sin(fov / 2 * .pi / 180) / zoom
let cam = SCNNode(); cam.camera = SCNCamera(); cam.camera!.fieldOfView = CGFloat(fov)
cam.camera!.zNear = Double(dist / 100); cam.camera!.zFar = Double(dist * 10)
cam.position = SCNVector3(Float(target.x) + d.x * dist, Float(target.y) + d.y * dist, Float(target.z) + d.z * dist)
cam.look(at: target)
scene.rootNode.addChildNode(cam)
let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 900
sun.light!.castsShadow = true; sun.light!.shadowMode = .forward; sun.light!.shadowSampleCount = 8; sun.light!.shadowRadius = 2; sun.light!.shadowBias = 4; sun.light!.shadowMapSize = CGSize(width: 4096, height: 4096); sun.light!.shadowColor = NSColor(white: 0, alpha: 0.35)
sun.light!.orthographicScale = CGFloat(radius * 2.5); sun.light!.automaticallyAdjustsShadowProjection = true
sun.eulerAngles = SCNVector3(-1.0, 0.6, 0); scene.rootNode.addChildNode(sun)
let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 250
fill.eulerAngles = SCNVector3(-0.4, -2.2, 0); scene.rootNode.addChildNode(fill)
let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 380; scene.rootNode.addChildNode(amb)
scene.background.contents = NSColor(white: 0.95, alpha: 1)
let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
r.scene = scene; r.pointOfView = cam
let img = r.snapshot(atTime: 0, with: CGSize(width: 1600, height: 1000), antialiasingMode: .multisampling4X)
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
