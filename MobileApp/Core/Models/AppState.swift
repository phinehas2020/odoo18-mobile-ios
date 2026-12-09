import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published var deepLink: DeepLink?
}

enum DeepLink: Hashable {
    case inventoryHome
    case packingHome
    case packingShipment(id: Int)
    case manufacturingHome
    case manufacturingOrder(id: Int)
    case shopifyOrder(id: Int)
    case fulfillmentHome
    case salesHome
    case settings
    case picking(id: Int)
    case salesOrder(id: Int)
    case todoHome
    case todo(id: Int)
    case chatHome
    case chat(id: Int)
}
