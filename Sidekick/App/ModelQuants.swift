import BEN3Kit
import Foundation
import VoiceIsolatorMetal

/// BEN3 download quant for the automatic model. Maps onto
/// `BEN3ModelFormat` (fp16 / int8 `.ben3` repacks).
enum BEN3Quant: String, CaseIterable, Sendable, Identifiable {
    case fp16
    case int8

    var id: String { rawValue }
    nonisolated var packFormat: BEN3PackFormat {
        switch self {
        case .fp16: return .fp16
        case .int8: return .int8
        }
    }

    nonisolated var modelFormat: BEN3ModelFormat {
        switch self {
        case .fp16: return .fp16
        case .int8: return .int8
        }
    }

    /// Compute precision for loading this quant's pack. Both packs
    /// load at `.fp16` compute precision; only a `.pth` checkpoint
    /// needs `.fp32`.
    nonisolated var enginePrecision: BEN3Precision {
        switch self {
        case .fp16, .int8: return .fp16
        }
    }

    var label: String {
        switch self {
        case .fp16: return "FP16 (~230 MB)"
        case .int8: return "INT8 (~124 MB)"
        }
    }
}

/// Voice-isolation download quant for the automatic `.wvi` conversion.
/// Maps onto `WeightPrecision` from VoiceIsolatorMetal.
enum VoiceIsolationQuant: String, CaseIterable, Sendable, Identifiable {
    case fp16
    case q8
    case q4
    case mixed

    var id: String { rawValue }

    nonisolated var precision: WeightPrecision {
        switch self {
        case .fp16: return .fp16
        case .q8: return .q8
        case .q4: return .q4
        case .mixed: return .mixed
        }
    }

    var label: String {
        switch self {
        case .fp16: return "FP16 (largest)"
        case .q8: return "Q8 (balanced)"
        case .q4: return "Q4 (smallest)"
        case .mixed: return "Mixed Q8/Q4"
        }
    }

    /// Filename of the converted `.wvi` for this quant.
    var wviFilename: String { "voice-isolator-\(rawValue).wvi" }
}
