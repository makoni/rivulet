// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/mediaproxy (`rewriter.go`) (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// `genericProxyRewriter`, `shouldProxifyURL` and `ShouldProxifyURLWithMimeType`: which media
/// links of a document are rewritten, and the rule an attachment url is read with.
///
/// The document is read through the same parser the sanitizer reads with, and written back with
/// ``HTMLRender``, so a document the mode lets through is rewritten even when no link changes, as
/// the reference re-renders it. Each resource type in the configured order selects its elements in
/// document order, as goquery's `Find` answers them: `img` and a `source` inside a `picture` for
/// images, plus the `poster` of a `video` when videos are not themselves proxied; `audio` and a
/// `source` inside one for audio; `video` and a `source` inside one for video.
enum MediaProxyRewriter {
    /// Rewrites the media links of `document` with `proxify`, or answers the document unchanged
    /// when the mode is `none` or the parser refuses it.
    static func rewrite(_ document: String, mode: MediaProxyOptions.Mode, resourceTypes: [String],
        proxify: (String) -> String) -> String {
        if mode == .none { return document }

        let body: HTMLNode
        do {
            // Wrapped the way the sanitizer wraps its input, so the builder sees a document body.
            body = try HTMLFragmentTree(HTMLTokenizer("<body>" + document + "</body>")).build()
        } catch {
            return document
        }

        for mediaType in resourceTypes {
            switch mediaType {
            case "image":
                for element in elements(in: body, matching: { name, ancestors in
                    name == "img" || (name == "source" && ancestors.contains("picture"))
                }) {
                    rewriteAttribute("src", of: element, mode: mode, proxify: proxify)
                    if let srcset = value(of: "srcset", in: element) {
                        setValue(proxifiedSourceSet(srcset, mode: mode, proxify: proxify), of: "srcset",
                            in: element)
                    }
                }
                if !resourceTypes.contains("video") {
                    for video in elements(in: body, matching: { name, _ in name == "video" }) {
                        rewriteAttribute("poster", of: video, mode: mode, proxify: proxify)
                    }
                }
            case "audio":
                for element in elements(in: body, matching: { name, ancestors in
                    name == "audio" || (name == "source" && ancestors.contains("audio"))
                }) {
                    rewriteAttribute("src", of: element, mode: mode, proxify: proxify)
                }
            case "video":
                for element in elements(in: body, matching: { name, ancestors in
                    name == "video" || (name == "source" && ancestors.contains("video"))
                }) {
                    rewriteAttribute("src", of: element, mode: mode, proxify: proxify)
                    rewriteAttribute("poster", of: element, mode: mode, proxify: proxify)
                }
            default:
                continue
            }
        }

        return HTMLRender.innerHTML(of: body)
    }

    /// `shouldProxifyURL`: an absolute URL with a host, `http` in any mode but `none`, and `https`
    /// as well in `all`.
    static func shouldProxify(_ mediaURL: String, mode: MediaProxyOptions.Mode) -> Bool {
        guard let parsed = try? ParsedURL.parse(mediaURL), parsed.isAbsolute, !parsed.host.isEmpty else {
            return false
        }
        let scheme = parsed.scheme.lowercased()
        switch mode {
        case .all: return scheme == "http" || scheme == "https"
        case .httpOnly: return scheme == "http"
        case .none: return false
        }
    }

    /// `ShouldProxifyURLWithMimeType`: the URL rule, and a MIME type that starts with one of the
    /// resource types and a slash, whatever its case.
    static func shouldProxify(_ mediaURL: String, mimeType: String, mode: MediaProxyOptions.Mode,
        resourceTypes: [String]) -> Bool {
        guard shouldProxify(mediaURL, mode: mode) else { return false }
        let lowered = mimeType.lowercased()
        return resourceTypes.contains { lowered.hasPrefix($0 + "/") }
    }

    /// `proxifySourceSet`: every candidate the srcset parser reads, each rewritten when the rule
    /// allows it, joined back the way the reference joins them. A value with no candidate becomes
    /// the empty string.
    private static func proxifiedSourceSet(_ value: String, mode: MediaProxyOptions.Mode,
        proxify: (String) -> String) -> String {
        SrcSetParser.parse(value).map { candidate in
            var rewritten = candidate
            if shouldProxify(candidate.imageURL, mode: mode) {
                rewritten.imageURL = proxify(candidate.imageURL)
            }
            return rewritten.description
        }.joined(separator: ", ")
    }

    private static func rewriteAttribute(_ name: String, of element: HTMLNode, mode: MediaProxyOptions.Mode,
        proxify: (String) -> String) {
        guard let current = value(of: name, in: element), shouldProxify(current, mode: mode) else { return }
        setValue(proxify(current), of: name, in: element)
    }

    /// goquery's `Attr`: the first attribute with the name.
    private static func value(of name: String, in element: HTMLNode) -> String? {
        element.attributes.first { $0.name == name }?.value
    }

    /// goquery's `SetAttr` on an attribute the element has: the first one with the name.
    private static func setValue(_ value: String, of name: String, in element: HTMLNode) {
        guard let index = element.attributes.firstIndex(where: { $0.name == name }) else { return }
        element.attributes[index].value = value
    }

    /// The elements under `root` that `predicate` accepts, in document order; the predicate reads
    /// the element's name and the names of the elements above it.
    private static func elements(in root: HTMLNode, matching predicate: (String, [String]) -> Bool)
        -> [HTMLNode] {
        var found: [HTMLNode] = []
        var ancestors: [String] = []
        func walk(_ node: HTMLNode) {
            for child in node.children where child.kind == .element {
                if predicate(child.name, ancestors) { found.append(child) }
                ancestors.append(child.name)
                walk(child)
                ancestors.removeLast()
            }
        }
        walk(root)
        return found
    }
}
