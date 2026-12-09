import Foundation

struct DeepLinkParser {
    static func parse(userInfo: [AnyHashable: Any]) -> DeepLink? {
        if let deeplink = userInfo["deeplink"] as? [String: Any],
           let module = deeplink["module"] as? String {
            let id = deeplink["id"] as? Int
            switch module {
            case "packing":
                if let id { return .packingShipment(id: id) }
                return .packingHome
            case "inventory":
                if let id { return .picking(id: id) }
                return .inventoryHome
            case "manufacturing":
                if let id { return .manufacturingOrder(id: id) }
                return .manufacturingHome
            case "shopify":
                if let id, id > 0 { return .shopifyOrder(id: id) }
                return .fulfillmentHome
            case "sales":
                if let id { return .salesOrder(id: id) }
                return .salesHome
            case "todo", "project_todo":
                if let id { return .todo(id: id) }
                return .todoHome
            case "chat":
                if let id, id > 0 { return .chat(id: id) }
                return .chatHome
            case "settings":
                return .settings
            default:
                return nil
            }
        }
        return nil
    }
}
