import RealityKit
import simd

/// Each raised elbow retracts the opening on its own sleeve.
@MainActor
struct BearSleeveFit {
    private struct Arm {
        let shoulder, upperArm, forearm: Int
        let channels: [(set: Int, tucked: Int, turning: Int, raised: Int)]

        func weights(in joints: [Transform]) -> (tucked: Float, turning: Float, raised: Float) {
            let direction = (joints[shoulder].rotation * joints[upperArm].rotation).act(joints[forearm].translation)
            let lift = max(0, simd_normalize(direction).y + 0.62)
            func eased(_ progress: Float) -> Float {
                let t = min(1, progress)
                return t * t * (3 - 2 * t)
            }
            let raised = eased(lift / 1.15)
            let turning = eased(lift / 0.26) * (1 - raised)
            return (1 - raised - turning, turning, raised)
        }
    }

    private let arms: [Arm]

    init?(model: ModelEntity, joints: [String]) {
        guard let mesh = model.model?.mesh else { return nil }
        let component = BlendShapeWeightsComponent(weightsMapping: .init(meshResource: mesh))
        arms = ["L", "R"].compactMap { side in
            guard let shoulder = joints.firstIndex(where: { $0.hasSuffix("/Shoulder_" + side) }),
                  let upperArm = joints.firstIndex(where: { $0.hasSuffix("/UpperArm_" + side) }),
                  let forearm = joints.firstIndex(where: { $0.hasSuffix("/Forearm_" + side) }) else { return nil }
            let channels = component.weightSet.enumerated().compactMap { set, data -> (Int, Int, Int, Int)? in
                guard let tucked = data.weightNames.firstIndex(of: "TuckedSleeve_" + side),
                      let turning = data.weightNames.firstIndex(of: "TurningSleeve_" + side),
                      let raised = data.weightNames.firstIndex(of: "WaveSleeve_" + side) else { return nil }
                return (set, tucked, turning, raised)
            }
            return channels.isEmpty ? nil : Arm(shoulder: shoulder, upperArm: upperArm, forearm: forearm, channels: channels)
        }
        guard !arms.isEmpty else { return nil }
        model.components.set(component)
    }

    func apply(to model: ModelEntity, joints: [Transform]) {
        guard var component = model.components[BlendShapeWeightsComponent.self] else { return }
        var changed = false
        for arm in arms {
            let weights = arm.weights(in: joints)
            for channel in arm.channels {
                let group = component.weightSet[channel.set]
                guard group.weights[channel.tucked] != weights.tucked ||
                      group.weights[channel.turning] != weights.turning ||
                      group.weights[channel.raised] != weights.raised else { continue }
                component.weightSet[channel.set].weights[channel.tucked] = weights.tucked
                component.weightSet[channel.set].weights[channel.turning] = weights.turning
                component.weightSet[channel.set].weights[channel.raised] = weights.raised
                changed = true
            }
        }
        if changed { model.components.set(component) }
    }
}
