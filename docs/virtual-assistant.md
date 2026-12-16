# Virtual Assistant Viewer

The menu-bar app includes an optional local SceneKit assistant window. Its built-in character has a calm breathing/wave animation, can float above other windows, and does not require a model download.

The first import path supports formats SceneKit can load locally: USDZ, DAE, SCN, and OBJ. For a Mixamo character:

1. Export FBX from Mixamo with the desired animation.
2. Import the FBX into Blender.
3. Check scale, armature, materials, and animation playback.
4. Export DAE, or use a local USDZ conversion workflow.
5. Choose **Virtual Assistant → Import avatar…** in BodyDouble.

The importer preflights the selected file and reports an actionable conversion error instead of claiming that an unsupported or malformed asset loaded. It reports mesh, skinned-node, and animation-track counts, and SceneKit animation tracks embedded in a valid converted asset use the scene time base automatically.

Selecting a `.vrm` file now performs a bounded, read-only GLB metadata preflight. It validates glTF 2.0 framing, recognizes the `VRM` (0.x) and `VRMC_vrm` (1.0) extensions, and reports humanoid mapping, expressions, and spring-bone metadata. It does not upload, convert, or render the asset.

Direct rendering remains deliberately unsupported rather than silently losing VRM behavior. A production path needs a pinned, source-audited glTF/VRM runtime, expression and material support, spring-bone simulation, and license review. The preferred integration is a native loader that returns a SceneKit-compatible scene and a canonical humanoid-bone map. A fully local `three-vrm` WebKit bundle is a fallback only if all JavaScript/assets are bundled, networking is disabled, content security policy forbids remote loads, and the WebView has no app-control bridge.

For Mixamo retargeting, the next seam is:

1. Normalize Mixamo bone names into a canonical humanoid map (hips, spine, chest, neck, head, limbs, hands, and feet).
2. Read the imported VRM humanoid map instead of relying on node-name guesses.
3. Retarget local animation transforms in a neutral T-pose, correcting scale and coordinate handedness.
4. Keep facial expressions and spring bones separate from body animation.
5. Add local fixture assets whose redistribution licenses permit repository use, then test idle, speaking, and intervention gestures.

The current viewer, SceneKit import statistics, and VRM metadata probe establish the UI, privacy boundary, and format-detection layer for that work without committing the app to an unaudited runtime.
