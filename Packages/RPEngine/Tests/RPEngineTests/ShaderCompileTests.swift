import Metal
import Testing

@testable import RPEngine

/// Every other GPU test steps aside when there is no `MetalContext`, which is
/// right on a machine without a GPU and hides a shader that does not compile.
@Suite("Shaders")
struct ShaderCompileTests {
    @Test("The shaders compile wherever there is a GPU")
    func compile() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        _ = try MetalContext()
    }
}
