import CircuitCore

struct MCPTool {
    var name: String
    var description: String
    var properties: [String: JSONValue] = [:]
    var required: [String] = []

    var json: JSONValue {
        ["name": .string(name), "description": .string(description),
         "inputSchema": ["type": "object", "properties": .object(properties),
                         "required": .array(required.map { .string($0) }), "additionalProperties": false]]
    }

    private static func field(_ type: String, _ description: String) -> JSONValue {
        ["type": .string(type), "description": .string(description)]
    }

    private static func strings(_ description: String) -> JSONValue {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }

    private static func choice(_ values: [String]) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) })]
    }

    private static let x = field("integer", "Grid column (1 unit = 2.54 mm)")
    private static let y = field("integer", "Grid row, increasing downwards")
    private static let rotation: JSONValue = ["type": "integer", "enum": [0, 90, 180, 270]]
    private static let properties = field("object", "Property values by key; see list_catalog")
    private static let discard = field("boolean", "Replace the open circuit even if it has unsaved changes")

    private static let endpoint: JSONValue = [
        "type": "object",
        "description": "componentPin needs componentID and pinID; breadboardHole needs breadboardID and holeID (e.g. A1, T+5); gridJunction needs x and y",
        "properties": [
            "type": choice(["componentPin", "breadboardHole", "gridJunction"]),
            "componentID": ["type": "string"], "pinID": ["type": "string"],
            "breadboardID": ["type": "string"], "holeID": ["type": "string"],
            "x": x, "y": y
        ],
        "required": ["type"]
    ]

    static let all: [MCPTool] = [
        MCPTool(name: "get_circuit_state",
                description: "The open circuit: parts with pin positions, wires, live readings, diagnostics, BOM and SPICE netlist."),
        MCPTool(name: "get_circuit_screenshot", description: "A PNG rendering of the open circuit."),
        MCPTool(name: "list_catalog", description: "Search the parts library for typeIDs, pins and properties.",
                properties: ["query": field("string", "Text to search for"), "category": field("string", "Category name")]),
        MCPTool(name: "add_breadboard", description: "Add a breadboard. The custom options apply to kind “custom”.",
                properties: ["kind": choice(BreadboardKind.allCases.map(\.rawValue)), "x": x, "y": y,
                             "customColumns": field("integer", "4–100"),
                             "hasTopPowerRails": ["type": "boolean"], "hasBottomPowerRails": ["type": "boolean"],
                             "hasTerminalStrips": ["type": "boolean"], "label": ["type": "string"]]),
        MCPTool(name: "add_component", description: "Place a part. Omit x and y to use free space.",
                properties: ["typeID": field("string", "From list_catalog"), "x": x, "y": y, "rotation": rotation,
                             "label": ["type": "string"], "properties": properties],
                required: ["typeID"]),
        MCPTool(name: "update_component",
                description: "Move, rotate, relabel or set properties of a part, found by id (or by label when id is omitted).",
                properties: ["id": ["type": "string"], "label": field("string", "New label if id is given, otherwise the part to find"),
                             "x": x, "y": y, "rotation": rotation, "properties": properties]),
        MCPTool(name: "remove_items", description: "Delete parts, breadboards and wires as one undo step.",
                properties: ["componentIDs": strings("Component ids or labels"),
                             "breadboardIDs": strings("Breadboard ids or labels"), "wireIDs": strings("Wire ids")]),
        MCPTool(name: "connect_wire", description: "Wire two endpoints together.",
                properties: ["start": endpoint, "end": endpoint,
                             "color": choice(WireColor.allCases.map(\.rawValue)),
                             "routingStyle": choice(WireRoutingStyle.allCases.map(\.rawValue))],
                required: ["start", "end"]),
        MCPTool(name: "set_simulate_mode", description: "Switch Simulate mode on or off and return readings. Turning it on does not start the clock: readings are the state at t = 0 until the user presses Play.",
                properties: ["enabled": ["type": "boolean"]], required: ["enabled"]),
        MCPTool(name: "run_erc_lint", description: "Simulate and run the electrical rules check."),
        MCPTool(name: "undo", description: "Undo the last change to the open circuit."),
        MCPTool(name: "run_analysis",
                description: "Solve the circuit without changing it. dc gives the operating point, ac a Bode sweep from a source to a probed part, transient the probed part over time.",
                properties: ["kind": choice(["dc", "ac", "transient"]),
                             "probe": field("string", "Part id or label to read (ac and transient)"),
                             "source": field("string", "Source part id or label (ac)"),
                             "startHz": field("number", "Default 1"), "endHz": field("number", "Default 100000"),
                             "pointsPerDecade": field("integer", "1–50, default 10"),
                             "duration": field("number", "Seconds (transient)"),
                             "timeStep": field("number", "Seconds (transient), default duration / 200")],
                required: ["kind"]),
        MCPTool(name: "get_pcb_state",
                description: "The PCB layout: boards, footprints, tracks, vias and design rule problems."),
        MCPTool(name: "export_gerber",
                description: "The fabrication files for the PCB (Gerber and Excellon drill) as text. Nothing is written to disk."),
        MCPTool(name: "load_template", description: "Open a starter template. Omit templateID to list them.",
                properties: ["templateID": ["type": "string"], "discardUnsavedChanges": discard]),
        MCPTool(name: "import_spice", description: "Replace the open circuit with one built from a SPICE netlist. A file of only .SUBCKT or .MODEL definitions adds them as custom ICs instead.",
                properties: ["netlist": field("string", "Netlist text"), "title": ["type": "string"],
                             "discardUnsavedChanges": discard],
                required: ["netlist"])
    ]
}
