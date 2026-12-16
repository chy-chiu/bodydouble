import AppKit
import BodyDoubleCore
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

struct VirtualAssistantWindowView: View {
    @ObservedObject var state: MenuAppState
    @State private var modelURL: URL?
    @State private var status = "Using the built-in local assistant. Import a converted model to experiment with your own avatar."

    var body: some View {
        VStack(spacing: 0) {
            SceneAssistantView(modelURL: modelURL)
                .background(
                    LinearGradient(colors: [.indigo.opacity(0.28), .cyan.opacity(0.08)], startPoint: .top, endPoint: .bottom)
                )
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button("Import avatar…") { importAvatar() }
                    Button("Use built-in") { modelURL = nil; status = "Using the built-in local assistant." }
                    Toggle("Float above other windows", isOn: Binding(
                        get: { state.assistantAlwaysOnTop },
                        set: { state.setAssistantAlwaysOnTop($0) }
                    ))
                    Spacer()
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("VRM / Mixamo notes") {
                    Text("SceneKit can load local USDZ, DAE, SCN, and OBJ assets. Export a Mixamo character as FBX, convert it to DAE or USDZ in Blender, and import it here. Direct VRM loading needs a bundled glTF/VRM runtime; the viewer recognizes .vrm files and reports that boundary without uploading the model.")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
            }.padding(12)
        }
        .frame(minWidth: 420, minHeight: 560)
    }

    private func importAvatar() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["usdz", "dae", "scn", "obj", "vrm"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension.lowercased() == "vrm" {
            modelURL = nil
            do {
                let metadata = try VRMAssetProbe.inspect(url: url)
                let capabilities = [
                    metadata.hasHumanoid ? "humanoid map" : nil,
                    metadata.hasExpressions ? "expressions" : nil,
                    metadata.usesSpringBones ? "spring bones" : nil
                ].compactMap { $0 }.joined(separator: ", ")
                status = "Validated local VRM \(metadata.specificationVersion) metadata\(capabilities.isEmpty ? "" : " (\(capabilities))"). Rendering still needs a bundled VRM runtime; nothing was uploaded."
            } catch {
                status = "VRM preflight failed: \(error.localizedDescription) Nothing was uploaded."
            }
        } else {
            do {
                let scene = try SCNScene(
                    url: url,
                    options: [
                        SCNSceneSource.LoadingOption.animationImportPolicy:
                            SCNSceneSource.AnimationImportPolicy.playUsingSceneTimeBase
                    ]
                )
                let summary = scene.assetSummary
                modelURL = url
                status = "Loaded \(url.lastPathComponent) locally: \(summary.geometryCount) mesh node(s), \(summary.skinnedNodeCount) skinned node(s), \(summary.animationCount) animation track(s). Embedded animations play automatically."
            } catch {
                modelURL = nil
                status = "Could not load \(url.lastPathComponent) with SceneKit. Re-export the Mixamo asset as DAE or USDZ and verify its textures and armature."
            }
        }
    }
}

private extension SCNScene {
    var assetSummary: (geometryCount: Int, skinnedNodeCount: Int, animationCount: Int) {
        var geometryCount = 0
        var skinnedNodeCount = 0
        var animationCount = rootNode.animationKeys.count
        rootNode.enumerateChildNodes { node, _ in
            if node.geometry != nil { geometryCount += 1 }
            if node.skinner != nil { skinnedNodeCount += 1 }
            animationCount += node.animationKeys.count
        }
        return (geometryCount, skinnedNodeCount, animationCount)
    }
}

struct SceneAssistantView: NSViewRepresentable {
    var modelURL: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        view.rendersContinuously = true
        context.coordinator.install(modelURL: modelURL, in: view)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        guard context.coordinator.loadedURL != modelURL else { return }
        context.coordinator.install(modelURL: modelURL, in: view)
    }

    @MainActor final class Coordinator {
        var loadedURL: URL?

        func install(modelURL: URL?, in view: SCNView) {
            loadedURL = modelURL
            let scene: SCNScene
            if let modelURL, let loaded = try? SCNScene(url: modelURL, options: [SCNSceneSource.LoadingOption.animationImportPolicy: SCNSceneSource.AnimationImportPolicy.playUsingSceneTimeBase]) {
                scene = preparedScene(containing: loaded)
            } else {
                scene = builtInAssistantScene()
            }
            view.scene = scene
            view.pointOfView = scene.rootNode.childNode(withName: "camera", recursively: true)
            scene.isPaused = false
        }

        private func preparedScene(containing loaded: SCNScene) -> SCNScene {
            let scene = SCNScene()
            let wrapper = SCNNode()
            loaded.rootNode.childNodes.forEach { wrapper.addChildNode($0.clone()) }
            let bounds = wrapper.boundingBox
            let height = max(bounds.max.y - bounds.min.y, 0.1)
            let scale = 2.4 / height
            wrapper.scale = SCNVector3(scale, scale, scale)
            wrapper.position.y = -bounds.min.y * scale - 1.2
            scene.rootNode.addChildNode(wrapper)
            installEnvironment(in: scene)
            return scene
        }

        private func builtInAssistantScene() -> SCNScene {
            let scene = SCNScene()
            let root = SCNNode()
            root.name = "assistant"

            let bodyMaterial = material(NSColor(calibratedRed: 0.35, green: 0.42, blue: 0.92, alpha: 1))
            let accentMaterial = material(NSColor(calibratedRed: 0.20, green: 0.82, blue: 0.78, alpha: 1))
            let skinMaterial = material(NSColor(calibratedRed: 0.93, green: 0.72, blue: 0.58, alpha: 1))
            let darkMaterial = material(NSColor(calibratedWhite: 0.12, alpha: 1))

            let torso = node(SCNCapsule(capRadius: 0.34, height: 1.25), material: bodyMaterial, position: SCNVector3(0, 0.05, 0))
            root.addChildNode(torso)
            let head = node(SCNSphere(radius: 0.38), material: skinMaterial, position: SCNVector3(0, 0.98, 0))
            root.addChildNode(head)

            for x: Float in [-0.14, 0.14] {
                let eye = node(SCNSphere(radius: 0.035), material: darkMaterial, position: SCNVector3(x, 1.04, 0.35))
                root.addChildNode(eye)
            }
            let smile = node(SCNTorus(ringRadius: 0.105, pipeRadius: 0.014), material: darkMaterial, position: SCNVector3(0, 0.90, 0.35))
            smile.eulerAngles.x = .pi / 2
            smile.scale.y = 0.45
            root.addChildNode(smile)

            let hair = node(SCNSphere(radius: 0.39), material: darkMaterial, position: SCNVector3(0, 1.10, -0.03))
            hair.scale.y = 0.58
            root.addChildNode(hair)

            let leftArm = limb(x: -0.48, y: 0.20, material: skinMaterial)
            let rightArm = limb(x: 0.48, y: 0.20, material: skinMaterial)
            root.addChildNode(leftArm); root.addChildNode(rightArm)
            for x: Float in [-0.20, 0.20] {
                let leg = node(SCNCapsule(capRadius: 0.12, height: 0.82), material: accentMaterial, position: SCNVector3(x, -0.82, 0))
                root.addChildNode(leg)
            }

            let breathe = SCNAction.sequence([
                .scale(to: 1.018, duration: 1.7),
                .scale(to: 1.0, duration: 1.7)
            ])
            breathe.timingMode = .easeInEaseOut
            torso.runAction(.repeatForever(breathe), forKey: "breathing")
            let wave = SCNAction.sequence([
                .rotateTo(x: 0, y: 0, z: -1.15, duration: 0.6),
                .rotateBy(x: 0, y: 0, z: 0.35, duration: 0.3),
                .rotateBy(x: 0, y: 0, z: -0.35, duration: 0.3),
                .wait(duration: 2.4)
            ])
            wave.timingMode = .easeInEaseOut
            rightArm.runAction(.repeatForever(wave), forKey: "wave")

            scene.rootNode.addChildNode(root)
            installEnvironment(in: scene)
            return scene
        }

        private func installEnvironment(in scene: SCNScene) {
            let camera = SCNNode()
            camera.name = "camera"
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 38
            camera.position = SCNVector3(0, 0.05, 5.4)
            camera.look(at: SCNVector3(0, 0, 0))
            scene.rootNode.addChildNode(camera)

            let key = SCNNode()
            key.light = SCNLight(); key.light?.type = .area; key.light?.intensity = 900
            key.position = SCNVector3(2.5, 3.5, 4)
            scene.rootNode.addChildNode(key)
            let fill = SCNNode()
            fill.light = SCNLight(); fill.light?.type = .ambient; fill.light?.intensity = 380
            fill.light?.color = NSColor(calibratedRed: 0.65, green: 0.72, blue: 1, alpha: 1)
            scene.rootNode.addChildNode(fill)

            let floor = SCNNode(geometry: SCNFloor())
            floor.geometry?.firstMaterial?.diffuse.contents = NSColor(calibratedWhite: 0.16, alpha: 0.18)
            floor.geometry?.firstMaterial?.roughness.contents = 0.8
            floor.position.y = -1.25
            scene.rootNode.addChildNode(floor)
        }

        private func limb(x: Float, y: Float, material: SCNMaterial) -> SCNNode {
            let pivot = SCNNode()
            pivot.position = SCNVector3(x, y + 0.36, 0)
            let arm = node(SCNCapsule(capRadius: 0.10, height: 0.76), material: material, position: SCNVector3(0, -0.36, 0))
            pivot.addChildNode(arm)
            return pivot
        }

        private func node(_ geometry: SCNGeometry, material: SCNMaterial, position: SCNVector3) -> SCNNode {
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.position = position
            return node
        }

        private func material(_ color: NSColor) -> SCNMaterial {
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.roughness.contents = 0.72
            return material
        }
    }
}

extension MenuAppState {
    func showAssistantWindow() {
        if let assistantWindow { assistantWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let hosting = NSHostingController(rootView: VirtualAssistantWindowView(state: self))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "BodyDouble Virtual Assistant"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.level = assistantAlwaysOnTop ? .floating : .normal
        window.center()
        window.makeKeyAndOrderFront(nil)
        assistantWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func setAssistantAlwaysOnTop(_ enabled: Bool) {
        assistantAlwaysOnTop = enabled
        assistantWindow?.level = enabled ? .floating : .normal
        try? store?.saveSetting(key: "assistant_always_on_top", value: enabled)
    }
}
