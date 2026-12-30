import Testing
@testable import CircuitCore

@Suite struct SpiceMOSFETTests {
    @Test func pChannelModelsImportAndExportWithTheirPolarity() throws {
        let netlist = """
        * high side switch
        M1 out gate vdd vdd PSW
        R1 out 0 1k
        .model PSW PMOS(VTO=-2.5 RD=0.3)
        .end
        """
        let imported = SPICEImporter.importNetlist(netlist)
        #expect(imported.warnings.isEmpty, "\(imported.warnings)")
        let part = try #require(imported.document.components.first { $0.typeID == "p_mosfet" })
        #expect(part.properties["vThreshold"] == .double(2.5))
        #expect(SPICEExporter.export(document: imported.document).contains("PMOS(VTO=-2.5"))
    }
}
