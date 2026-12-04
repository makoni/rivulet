// Ported from golang.org/x/net/html (`parse.go` and `foreign.go`) (BSD-3-Clause), the parser goquery
// builds its documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// The foreign-content rules of the reference's tree builder: the context an element is read in, and the
/// names that context gives the element.
///
/// SwiftSoup's parser has no foreign content and lowercases every tag name and attribute key, so the case
/// the reference's tables want in SVG and MathML is lost. `ScraperDocument` walks the tree SwiftSoup built
/// and writes back the names these tables give. `docs/parity.md`, "Scraper (stage 9)", says where the trees
/// themselves differ: a `breakout` element the reference reads out of foreign content stays where SwiftSoup
/// put it, so the rule is read on the tree as SwiftSoup built it.
enum ScraperForeignContent {
    /// The context an element is read in, which is the namespace the reference gives it.
    enum Context {
        case html
        case svg
        case math
    }

    /// `svgTagNameAdjustments`: the names SVG wants, which the tokenizer has lowercased. The SVG context is
    /// the only one with a table of tag names.
    static let svgTagNames: [String: String] = [
        "altglyph": "altGlyph",
        "altglyphdef": "altGlyphDef",
        "altglyphitem": "altGlyphItem",
        "animatecolor": "animateColor",
        "animatemotion": "animateMotion",
        "animatetransform": "animateTransform",
        "clippath": "clipPath",
        "feblend": "feBlend",
        "fecolormatrix": "feColorMatrix",
        "fecomponenttransfer": "feComponentTransfer",
        "fecomposite": "feComposite",
        "feconvolvematrix": "feConvolveMatrix",
        "fediffuselighting": "feDiffuseLighting",
        "fedisplacementmap": "feDisplacementMap",
        "fedistantlight": "feDistantLight",
        "feflood": "feFlood",
        "fefunca": "feFuncA",
        "fefuncb": "feFuncB",
        "fefuncg": "feFuncG",
        "fefuncr": "feFuncR",
        "fegaussianblur": "feGaussianBlur",
        "feimage": "feImage",
        "femerge": "feMerge",
        "femergenode": "feMergeNode",
        "femorphology": "feMorphology",
        "feoffset": "feOffset",
        "fepointlight": "fePointLight",
        "fespecularlighting": "feSpecularLighting",
        "fespotlight": "feSpotLight",
        "fetile": "feTile",
        "feturbulence": "feTurbulence",
        "foreignobject": "foreignObject",
        "glyphref": "glyphRef",
        "lineargradient": "linearGradient",
        "radialgradient": "radialGradient",
        "textpath": "textPath",
    ]

    /// `mathMLAttributeAdjustments`.
    static let mathMLAttributeNames: [String: String] = [
        "definitionurl": "definitionURL",
    ]

    /// `svgAttributeAdjustments`.
    static let svgAttributeNames: [String: String] = [
        "attributename": "attributeName",
        "attributetype": "attributeType",
        "basefrequency": "baseFrequency",
        "baseprofile": "baseProfile",
        "calcmode": "calcMode",
        "clippathunits": "clipPathUnits",
        "diffuseconstant": "diffuseConstant",
        "edgemode": "edgeMode",
        "filterunits": "filterUnits",
        "glyphref": "glyphRef",
        "gradienttransform": "gradientTransform",
        "gradientunits": "gradientUnits",
        "kernelmatrix": "kernelMatrix",
        "kernelunitlength": "kernelUnitLength",
        "keypoints": "keyPoints",
        "keysplines": "keySplines",
        "keytimes": "keyTimes",
        "lengthadjust": "lengthAdjust",
        "limitingconeangle": "limitingConeAngle",
        "markerheight": "markerHeight",
        "markerunits": "markerUnits",
        "markerwidth": "markerWidth",
        "maskcontentunits": "maskContentUnits",
        "maskunits": "maskUnits",
        "numoctaves": "numOctaves",
        "pathlength": "pathLength",
        "patterncontentunits": "patternContentUnits",
        "patterntransform": "patternTransform",
        "patternunits": "patternUnits",
        "pointsatx": "pointsAtX",
        "pointsaty": "pointsAtY",
        "pointsatz": "pointsAtZ",
        "preservealpha": "preserveAlpha",
        "preserveaspectratio": "preserveAspectRatio",
        "primitiveunits": "primitiveUnits",
        "refx": "refX",
        "refy": "refY",
        "repeatcount": "repeatCount",
        "repeatdur": "repeatDur",
        "requiredextensions": "requiredExtensions",
        "requiredfeatures": "requiredFeatures",
        "specularconstant": "specularConstant",
        "specularexponent": "specularExponent",
        "spreadmethod": "spreadMethod",
        "startoffset": "startOffset",
        "stddeviation": "stdDeviation",
        "stitchtiles": "stitchTiles",
        "surfacescale": "surfaceScale",
        "systemlanguage": "systemLanguage",
        "tablevalues": "tableValues",
        "targetx": "targetX",
        "targety": "targetY",
        "textlength": "textLength",
        "viewbox": "viewBox",
        "viewtarget": "viewTarget",
        "xchannelselector": "xChannelSelector",
        "ychannelselector": "yChannelSelector",
        "zoomandpan": "zoomAndPan",
    ]

    /// `breakout`: the elements that end foreign content, so they are read as HTML.
    static let breakoutElements: Set<String> = [
        "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em",
        "embed", "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu",
        "meta", "nobr", "ol", "p", "pre", "ruby", "s", "small", "span", "strong", "strike", "sub",
        "sup", "table", "tt", "u", "ul", "var",
    ]

    /// `htmlIntegrationPoint`: the foreign elements whose children are read as HTML.
    static let htmlIntegrationElements: Set<String> = ["desc", "foreignObject", "title"]

    /// `mathMLTextIntegrationPoint`: the MathML elements that are integration points. Of their start-tag
    /// children only those in ``mathTextIntegrationExceptions`` stay in MathML.
    static let mathTextIntegrationElements: Set<String> = ["mi", "mo", "mn", "ms", "mtext"]

    /// `mathMLTextIntegrationPoint` keeps these two start-tag children in MathML.
    static let mathTextIntegrationExceptions: Set<String> = ["mglyph", "malignmark"]

    /// `breakout` for `font`, which is not in the table: the element ends foreign content only when it has
    /// one of these attributes.
    static let fontAttributes: Set<String> = ["color", "face", "size"]

    /// `inForeignContent` and `parseForeignContent` together: the context `element` is read in, read from
    /// the context of the element it was inserted into. The checks are read in the reference's order: the
    /// MathML text integration point, `annotation-xml` with an `svg` start tag, `htmlIntegrationPoint`, then
    /// `breakout`.
    static func context(of element: Element, parent: Element, parentContext: Context) -> Context {
        switch parentContext {
        case .html:
            return contextOfStartTag(element)
        case .svg, .math:
            // `mathMLTextIntegrationPoint`: a start tag under one of these is read by the rules for the body,
            // except the two that stay in MathML.
            if isMathTextIntegrationPoint(parent, parentContext) {
                return mathTextIntegrationExceptions.contains(element.tagName())
                    ? parentContext : contextOfStartTag(element)
            }
            // `inForeignContent`: an `svg` start tag under `annotation-xml` is read by the rules for the body
            // whatever the encoding says, so it starts SVG.
            if parentContext == .math && parent.tagName() == "annotation-xml" && element.tagName() == "svg" {
                return contextOfStartTag(element)
            }
            if isIntegrationPoint(parent, parentContext) {
                return contextOfStartTag(element)
            }
            if isBreakout(element) {
                return .html
            }
            return parentContext
        }
    }

    /// `svgTagNameAdjustments`: the name the SVG context gives the element; the other contexts have no tag
    /// table, so the name the parser read is the name it keeps.
    static func tagName(of element: Element, _ context: Context) -> String {
        context == .svg ? (svgTagNames[element.tagName()] ?? element.tagName()) : element.tagName()
    }

    /// `adjustAttributeNames`: the name the foreign tables give an attribute key. The HTML context has no
    /// table, so a key the parser lowercased stays lowercased.
    static func attributeName(_ key: String, _ context: Context) -> String {
        switch context {
        case .html:
            return key
        case .svg:
            return svgAttributeNames[key] ?? key
        case .math:
            return mathMLAttributeNames[key] ?? key
        }
    }

    /// `mathMLTextIntegrationPoint`: the MathML element whose start-tag children the rules for the body read.
    private static func isMathTextIntegrationPoint(_ parent: Element, _ context: Context) -> Bool {
        context == .math && mathTextIntegrationElements.contains(parent.tagName())
    }

    /// Whether `parent` is an integration point: the element whose children are read as HTML, the reference's
    /// `htmlIntegrationPoint`.
    private static func isIntegrationPoint(_ parent: Element, _ context: Context) -> Bool {
        switch context {
        case .html:
            return false
        case .svg:
            return htmlIntegrationElements.contains(parent.tagName())
        case .math:
            // `annotation-xml` is an integration point only for the encoding it says the page is HTML in.
            guard parent.tagName() == "annotation-xml" else { return false }
            let encoding = (try? parent.attr("encoding")) ?? ""
            return encoding.lowercased() == "text/html" || encoding.lowercased() == "application/xhtml+xml"
        }
    }

    /// `breakout`, read on the element the reference inserted.
    private static func isBreakout(_ element: Element) -> Bool {
        if breakoutElements.contains(element.tagName()) {
            return true
        }
        if element.tagName() == "font" {
            return fontAttributes.contains(where: { element.hasAttr($0) })
        }
        return false
    }

    /// The context a start tag asks for on its own: `inBodyIM` gives an `svg` or `math` start tag a foreign
    /// namespace even when the token is read as HTML.
    private static func contextOfStartTag(_ element: Element) -> Context {
        switch element.tagName() {
        case "svg":
            return .svg
        case "math":
            return .math
        default:
            return .html
        }
    }
}
