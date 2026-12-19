import Foundation
import libxml2

/// 用系统 HTML 解析器读取片源页面。节点保留文档引用，避免访问已释放的内容。
final class HTMLDocument {
    private let document: xmlDocPtr

    init(data: Data) throws {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue |
            HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard let parsed = data.withUnsafeBytes({ buffer in
            htmlReadMemory(buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count),
                           nil, "UTF-8", Int32(options))
        }) else {
            throw CatalogError.unexpectedPage
        }
        document = parsed
    }

    deinit {
        xmlFreeDoc(document)
    }

    func query(_ expression: String, below parent: xmlNodePtr? = nil) -> [Node] {
        guard let context = xmlXPathNewContext(document) else { return [] }
        defer { xmlXPathFreeContext(context) }
        context.pointee.node = parent
        guard let result = expression.withCString({ expression in
            xmlXPathEvalExpression(UnsafeRawPointer(expression).assumingMemoryBound(to: xmlChar.self), context)
        }) else { return [] }
        defer { xmlXPathFreeObject(result) }
        guard let nodes = result.pointee.nodesetval,
              let table = nodes.pointee.nodeTab, nodes.pointee.nodeNr > 0 else { return [] }
        return (0..<Int(nodes.pointee.nodeNr)).compactMap { index in
            table[index].map { Node(owner: self, pointer: $0) }
        }
    }

    static func hasClass(_ name: String) -> String {
        "contains(concat(' ', normalize-space(@class), ' '), ' \(name) ')"
    }

    struct Node {
        fileprivate let owner: HTMLDocument
        fileprivate let pointer: xmlNodePtr

        var text: String {
            string(xmlNodeGetContent(pointer))
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
        }

        func attribute(_ name: String) -> String {
            name.withCString { name in
                string(xmlGetProp(pointer, UnsafeRawPointer(name).assumingMemoryBound(to: xmlChar.self)))
            }
        }

        func query(_ xpath: String) -> [Node] {
            owner.query(xpath, below: pointer)
        }

        private func string(_ value: UnsafeMutablePointer<xmlChar>?) -> String {
            guard let value else { return "" }
            defer { xmlFree(value) }
            return String(cString: UnsafeRawPointer(value).assumingMemoryBound(to: CChar.self))
        }
    }
}
