import Foundation

/// Native form presentation preserves the engine's opaque option and reference values.
/// These helpers choose controls and edit lists; they do not interpret CAD semantics.
enum ModellingFormPresentation {
    static let automaticExtrudeDepthKey = "SolidCraft.workspace.automaticExtrudeDepth"
    static let compactToolControlsKey = "SolidCraft.workspace.compactToolControls"
    static let tuckExtrudeOptionsKey = "SolidCraft.workspace.tuckExtrudeOptions"
    static let rollbackEditingKey = "SolidCraft.workspace.rollbackFeatureEditing"

    static func compactToolControls(_ stored: Bool?) -> Bool { stored ?? true }

    enum ControlPlacement: Equatable { case primary, additional, hidden }

    private static func usesThreadControls(operation: String?, params: [String: PresentationJSON]) -> Bool {
        operation == "solid.thread" || operation == "timeline.edit" && params["designation"] != nil && params["modeled"] != nil
    }

    static func visibleField(_ key: String, operation: String?, params: [String: PresentationJSON]) -> Bool {
        !usesThreadControls(operation: operation, params: params) || key != "length" || params["extent"] == .string("length")
    }

    /// Keep the editable values and unfilled inputs in the small tool card.
    /// References remain opaque; populated sources and secondary choices are
    /// still available under More options without opening Properties.
    static func placement<Workspace>(_ field: ModellingResponse<Workspace>.Field, operation: String?,
                                     params: [String: PresentationJSON]) -> ControlPlacement {
        if !visibleField(field.key, operation: operation, params: params) { return .hidden }
        if operation == "solid.move" { return .primary }
        if usesThreadControls(operation: operation, params: params) {
            if ["modeled", "extent"].contains(field.key) { return .primary }
        }
        if field.key == "name", operation?.hasPrefix("solid.") != true { return .primary }
        if field.key == "targets", params["operation"] == .string("new") || params["operation"] == .string("new_body") { return .additional }
        if field.key == "features", params["source_mode"] == .string("bodies") { return .additional }
        if field.key == "bodies", params["source_mode"] == .string("features") { return .additional }
        if ["reference", "references", "face_pick", "body_pick", "bodies_pick"].contains(field.kind) {
            let value = PresentationJSON.parameter(field.key, in: params)
            let empty = value == nil || value == .null || value == .string("") || value == .array([])
            if empty { return .primary }
            return operation == "sketch.fillet" && field.key == "edges" ? .hidden : .additional
        }
        if field.kind == "inline_choice" || ["operation", "chamfer_mode", "source_mode"].contains(field.key) { return .primary }
        if field.kind == "choice" || field.key == "name" && operation?.hasPrefix("solid.") == true { return .additional }
        if operation == "solid.extrude", !["distance", "height"].contains(field.key) { return .additional }
        return .primary
    }

    static func rollbackEditing(_ stored: Bool?) -> Bool { stored ?? true }

    static func sketchEditParameters(_ params: [String: Any], rollback: Bool) -> [String: Any] {
        guard rollback else { return params }
        var result = params
        result["restore_marker"] = NSNull()
        return result
    }

    /// Retain the latest source selection when taps arrive during a preview.
    static func isPickingMultipleInputs(selectionField: String?) -> Bool {
        guard let selectionField else { return false }
        return ["edges", "profile", "target", "tools"].contains(selectionField)
    }

    static func automaticallyPreviews(selectionField: String?) -> Bool {
        guard let selectionField else { return true }
        return !["target", "tools"].contains(selectionField)
    }

    static func needsCombineBodies(_ params: [String: PresentationJSON]) -> Bool {
        guard params["keep_tools"] != nil else { return false }
        guard case .string(let target) = params["target"], !target.isEmpty,
              case .array(let tools) = params["tools"], !tools.isEmpty else { return true }
        return tools.contains { value in
            guard case .string(let name) = value else { return true }
            return name.isEmpty || name == target
        }
    }

    static func usesDirectSurfaceControls<Workspace>(_ fields: [ModellingResponse<Workspace>.Field], compact: Bool) -> Bool {
        compact && fields.contains { $0.key == "edges" || $0.key == "faces" }
            && fields.contains { ["radius", "distance", "thickness"].contains($0.key) }
    }

    static func visibleSurfaceField(_ key: String, params: [String: PresentationJSON]) -> Bool {
        guard let mode = params["chamfer_mode"] else { return true }
        if key == "distance2" { return mode == .string("two_distances") }
        if key == "angle" { return mode == .string("angle") }
        return true
    }

    static func surfaceChoiceIcon(field: String, value: PresentationJSON) -> String? {
        guard case .string(let id) = value else { return nil }
        switch (field, id) {
        case ("chamfer_mode", "equal"): return "chamfer"
        case ("chamfer_mode", "two_distances"): return "sketch_chamfer_two_distances"
        case ("chamfer_mode", "angle"): return "sketch_chamfer_angle"
        case ("type", "constant"), ("type", "chord"), ("type", "curvature"): return "fillet"
        case ("direction", "inside"), ("direction", "outside"): return "shell"
        case ("direction", "both"): return "offset_two_sides"
        default: return nil
        }
    }

    static func initialParameters(operation: String?, feature: UInt64?, automatic: Bool, legacyDepth: Bool,
                                  supplied: [String: PresentationJSON]?) -> [String: PresentationJSON]? {
        guard automatic, operation == "solid.extrude", feature == nil, !legacyDepth else { return supplied }
        var params = supplied ?? [:]
        if params["distance"] == nil { params["distance"] = .string("") }
        return params
    }

    static func needsExtrusionDistance(_ params: [String: PresentationJSON]) -> Bool {
        guard params["profile"] != nil, params["through_all"] != .bool(true),
              case .string(let distance) = params["distance"] else { return false }
        return distance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func booleanValue(kind: String, options: [PresentationJSON], selected: PresentationJSON?) -> Bool? {
        guard kind == "choice", options.count == 2,
              options.contains(.bool(false)), options.contains(.bool(true)),
              let selected, case .bool(let value) = selected else { return nil }
        return value
    }

    static func removing(at index: Int, from values: [PresentationJSON]) -> [PresentationJSON]? {
        guard values.indices.contains(index) else { return nil }
        var result = values
        result.remove(at: index)
        return result
    }

    static func moving(from source: Int, to destination: Int, in values: [PresentationJSON]) -> [PresentationJSON]? {
        guard values.indices.contains(source), values.indices.contains(destination) else { return nil }
        var result = values
        let value = result.remove(at: source)
        result.insert(value, at: destination)
        return result
    }
}
