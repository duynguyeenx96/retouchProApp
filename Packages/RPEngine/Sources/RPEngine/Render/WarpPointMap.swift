import CoreGraphics

/// Where the face and head reshape puts each point of the photo, and back: the
/// deformation ``WarpRenderNode`` draws, solved per point on the CPU. For clicks on
/// the edited picture, whose tools store points of the original.
public struct WarpPointMap: Sendable {
    private let control: MLSDeformation.ControlPoints
    private let options: MLSDeformation.Options
    private let scale: Double

    /// `nil` when the request moves nothing.
    init?(control: MLSDeformation.ControlPoints?, imageSize: CGSize) {
        guard let control, control.count > 0, imageSize.width > 0, imageSize.height > 0 else {
            return nil
        }
        self.control = control
        options = FaceReshape.options(for: .preview)
        scale = max(Double(imageSize.width), Double(imageSize.height))
    }

    /// A point of the original → where the edited picture shows it. Pixels.
    public func edited(_ point: CGPoint) -> CGPoint {
        MLSDeformation.evaluate(point, control: control, options: options, scale: scale)
    }

    /// A point of the edited picture → the point of the original shown there.
    public func original(_ point: CGPoint) -> CGPoint {
        var guess = point
        for _ in 0..<30 {
            let shown = edited(guess)
            let step = CGPoint(x: point.x - shown.x, y: point.y - shown.y)
            guess = CGPoint(x: guess.x + step.x, y: guess.y + step.y)
            if abs(step.x) + abs(step.y) < 0.01 { break }
        }
        return guess
    }
}
