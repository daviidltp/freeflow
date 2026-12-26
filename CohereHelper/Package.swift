// swift-tools-version: 6.0
import PackageDescription

// Proceso auxiliar que transcribe en local con Cohere Transcribe 2 (Apache 2.0) sobre
// transcribe.cpp (MIT). Va aparte de la app para no tocar su compilación con swiftc y para
// que un fallo del modelo no cierre FreeFlow.
let package = Package(
    name: "CohereHelper",
    platforms: [.macOS(.v14)],
    targets: [
        .binaryTarget(
            name: "CTranscribe",
            url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
            checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
        ),
        .executableTarget(
            name: "freeflow-cohere",
            dependencies: ["CTranscribe"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                // La biblioteca va en Contents/Frameworks de la app; al compilar suelto, al lado.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"]),
            ]
        ),
    ]
)
