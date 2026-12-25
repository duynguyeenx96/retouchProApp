import Foundation
import RPCore
import Testing

@testable import RPEngine

/// Parsing a Lightroom / Camera Raw `.xmp` sidecar and mapping it onto
/// ``ColorSliders``' keys (`LightroomXMPImport.swift`).
@Suite("Lightroom .xmp import")
struct LightroomXMPImportTests {

    /// The attribute form real Lightroom exports write: every `crs:` field is
    /// an attribute on `rdf:Description`.
    static let attributeForm = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            crs:Version="17.0"
            crs:ProcessVersion="15.4"
            crs:Temperature="5000"
            crs:Tint="+15"
            crs:Exposure2012="+1.25"
            crs:Contrast2012="+20"
            crs:Highlights2012="-30"
            crs:Shadows2012="+40"
            crs:Vibrance="+18"
            crs:Saturation="-5"
            crs:SaturationAdjustmentRed="+10"
            crs:SaturationAdjustmentAqua="-20"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """

    /// The child-element form some tools write instead: same fields, as their
    /// own elements with the value as text content.
    static let elementForm = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
           <crs:Exposure2012>+0.50</crs:Exposure2012>
           <crs:Contrast2012>-10</crs:Contrast2012>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    // MARK: - Parsing

    @Test("Reads every field off rdf:Description's attributes")
    func parsesAttributeForm() throws {
        let settings = try LightroomXMPSettings.parse(Data(Self.attributeForm.utf8))
        #expect(settings.exposure2012 == 1.25)
        #expect(settings.contrast2012 == 20)
        #expect(settings.highlights2012 == -30)
        #expect(settings.shadows2012 == 40)
        #expect(settings.temperatureKelvin == 5000)
        #expect(settings.tint == 15)
        #expect(settings.vibrance == 18)
        #expect(settings.saturation == -5)
        #expect(settings.saturationAdjustment["red"] == 10)
        #expect(settings.saturationAdjustment["aqua"] == -20)
    }

    @Test("Reads fields written as child elements instead of attributes")
    func parsesElementForm() throws {
        let settings = try LightroomXMPSettings.parse(Data(Self.elementForm.utf8))
        #expect(settings.exposure2012 == 0.5)
        #expect(settings.contrast2012 == -10)
        #expect(settings.temperatureKelvin == nil)
    }

    @Test("Not XML throws invalidXML")
    func garbageThrowsInvalidXML() {
        #expect(throws: LightroomXMPError.invalidXML) {
            try LightroomXMPSettings.parse(Data("not xml at all <<<".utf8))
        }
    }

    @Test("Valid XML with none of the known fields throws noDevelopSettings")
    func unrelatedXMLThrowsNoDevelopSettings() {
        let xml = "<a><b>1</b></a>"
        #expect(throws: LightroomXMPError.noDevelopSettings) {
            try LightroomXMPSettings.parse(Data(xml.utf8))
        }
    }

    // MARK: - Mapping onto ColorSliders

    @Test("Exposure2012 (±5 EV) maps onto the ±100 exposure slider")
    func mapsExposure() {
        let settings = LightroomXMPSettings(exposure2012: 2.5)
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[ColorSliders.Key.exposure] == 50)
    }

    @Test("Contrast, Shadows carry straight over; Highlights is negated")
    func mapsToneSignConventions() {
        let settings = LightroomXMPSettings(contrast2012: 20, highlights2012: -30, shadows2012: 40)
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[ColorSliders.Key.contrast] == 20)
        #expect(overrides[ColorSliders.Key.highlights] == -30)
        #expect(overrides[ColorSliders.Key.shadows] == 40)
    }

    @Test("A preset's own white balance arrives; \"As Shot\" leaves the photo's")
    func absoluteWhiteBalance() throws {
        var settings = LightroomXMPSettings(temperatureKelvin: 5000, tint: 75, vibrance: 5)
        #expect(
            settings.colorSliderOverrides() == [
                ColorSliders.Key.vibrance: 5, EditState.PresetWhiteBalance.kelvin: 5000,
                EditState.PresetWhiteBalance.tint: 75,
            ])
        settings.whiteBalance = "As Shot"
        #expect(settings.colorSliderOverrides() == [ColorSliders.Key.vibrance: 5])
        let read = try LightroomXMPSettings.parse(Data(Self.preset.utf8))
        #expect(read.whiteBalance == "Custom" && ColorSliders(read.colorSection()).presetWhiteBalance
            == AsShotWhiteBalance(kelvin: 6389, tint: 17))
    }

    @Test("A non-raw sidecar's already-relative IncrementalTemperature is used directly")
    func mapsIncrementalTemperatureDirectly() {
        let settings = LightroomXMPSettings(incrementalTemperature: 42)
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[ColorSliders.Key.wbTemperature] == 42)
    }

    @Test("HSL saturation-adjustment bands map straight onto the matching HueBand key")
    func mapsHSLBands() {
        let settings = LightroomXMPSettings(saturationAdjustment: ["red": 10, "aqua": -20])
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[HueBand.red.key] == 10)
        #expect(overrides[HueBand.aqua.key] == -20)
        #expect(overrides[HueBand.blue.key] == nil)
    }

    @Test("A field the sidecar never carried is absent from the overrides, not defaulted to 0")
    func absentFieldsAreNotOverrides() {
        let settings = LightroomXMPSettings(exposure2012: 1)
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[ColorSliders.Key.exposure] != nil)
        #expect(overrides[ColorSliders.Key.contrast] == nil)
        #expect(overrides[ColorSliders.Key.curves] == nil)
    }

    @Test("Out-of-range values still clamp to the slider's own −100…100")
    func clampsExtremeValues() {
        let settings = LightroomXMPSettings(contrast2012: 500, vibrance: -900)
        let overrides = settings.colorSliderOverrides()
        #expect(overrides[ColorSliders.Key.contrast] == 100)
        #expect(overrides[ColorSliders.Key.vibrance] == -100)
    }

    // MARK: - docs/ADR-0032

    /// The shape Lightroom 11–15 presets have, with a profile and a mask that
    /// carry the same field names for something else.
    static let preset = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            crs:WhiteBalance="Custom" crs:Temperature="6389" crs:Tint="+17"
            crs:Whites2012="-33" crs:Blacks2012="+22" crs:ColorGradeBlending="100"
            crs:HueAdjustmentGreen="+56" crs:LuminanceAdjustmentOrange="+5"
            crs:SplitToningShadowHue="197" crs:SplitToningShadowSaturation="13"
            crs:SplitToningHighlightHue="45" crs:SplitToningHighlightSaturation="0"
            crs:SplitToningBalance="-33"
            crs:ColorGradeMidtoneHue="8" crs:ColorGradeMidtoneSat="8">
           <crs:ToneCurvePV2012>
            <rdf:Seq><rdf:li>0, 53</rdf:li><rdf:li>54, 62</rdf:li><rdf:li>255, 224</rdf:li></rdf:Seq>
           </crs:ToneCurvePV2012>
           <crs:ToneCurvePV2012Red>
            <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
           </crs:ToneCurvePV2012Red>
           <crs:Look><rdf:Description crs:Name="Adobe Color"><crs:Parameters>
            <rdf:Description crs:Blacks2012="-90" crs:Contrast2012="+70">
             <crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 9</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
            </rdf:Description></crs:Parameters></rdf:Description></crs:Look>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """

    @Test("Whites, HSL hue and luminance, grading and curves arrive; a profile's own do not")
    func readsGrading() throws {
        let section = try LightroomXMPSettings.parse(Data(Self.preset.utf8)).colorSection()
        #expect(
            section
                == EditSection(values: [
                    "whites": -33, "blacks": 22, "hslHueGreen": 56, "hslLumOrange": 5,
                    "gradeShadowHue": 197, "gradeShadowSat": 13, "gradeMidHue": 8, "gradeMidSat": 8,
                    "gradeBalance": -33, "gradeBlending": 50, "presetKelvin": 6389,
                    "presetTint": 17, "toneCurve": [[0, 53], [54, 62], [255, 224]],
                ]))
    }

    @Test("Camera calibration and the parametric curve arrive; the curve runs before the drawn one")
    func readsCalibration() throws {
        func section(_ attributes: String, _ body: String = "") throws -> EditSection {
            let text = """
                <rdf:RDF xmlns:rdf="r"><rdf:Description xmlns:crs="c" \(attributes)>\(body)
                </rdf:Description></rdf:RDF>
                """
            return try LightroomXMPSettings.parse(Data(text.utf8)).colorSection()
        }
        let calibrated = try section(
            #"crs:ShadowTint="-5" crs:RedHue="+25" crs:GreenSaturation="0" crs:BlueSaturation="-32""#)
        #expect(
            calibrated
                == EditSection(values: ["calRedHue": 25, "calBlueSat": -32]))

        let regions = #"crs:ParametricShadows="43" crs:ParametricShadowSplit="29""#
        let curve = try #require(try section(regions).toneCurve(.rgb))
        #expect(curve.value(at: 50) > 55)
        let both = try section(
            regions,
            "<crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 200</rdf:li></rdf:Seq></crs:ToneCurvePV2012>")
        let expected = curve.value(at: 60) * 200 / 255
        #expect(abs(try #require(both.toneCurve(.rgb)).value(at: 60) - expected) < 1)
    }

    @Test("Texture, Clarity, Dehaze, grain and either vignette arrive")
    func readsEffects() throws {
        func section(_ attributes: String) throws -> EditSection {
            let text = #"<rdf:RDF xmlns:rdf="r"><rdf:Description xmlns:crs="c" "# + attributes
                + "/></rdf:RDF>"
            return try LightroomXMPSettings.parse(Data(text.utf8)).colorSection()
        }
        #expect(
            try section(
                #"crs:Texture="-22" crs:Clarity2012="+7" crs:Dehaze="-2" crs:GrainAmount="34" crs:GrainSize="25" crs:VignetteAmount="-53" crs:VignetteMidpoint="22""#
            )
                == EditSection(values: [
                    "texture": -22, "clarity": 7, "dehaze": -2, "grain": 34, "grainSize": -50,
                    "vignette": -26, "vignetteReach": 37,
                ]))
        #expect(
            try section(
                #"crs:Texture="5" crs:GrainAmount="0" crs:GrainSize="25" crs:VignetteAmount="0" crs:PostCropVignetteAmount="-6" crs:PostCropVignetteMidpoint="50""#
            ) == EditSection(values: ["texture": 5, "vignette": -6]))
        #expect(
            try section(#"crs:LuminanceSmoothing="22" crs:ColorNoiseReduction="25""#)
                == EditSection(values: ["noise": 22]))
    }
}
