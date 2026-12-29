//
//  RoutedRelayHostProbe.swift
//  whitenoise-mac
//
//  Keeps the offline notice's relay probe off the network under a proxy.
//

import Foundation

/// The relay probe, asked only on a direct route.
///
/// The probe is a direct TCP handshake with the seed relays. Under a proxy that would show
/// them this Mac's address, which the proxy exists to hide, and before a route is chosen
/// nothing may connect at all. Then the interface reading alone answers: no probe is not
/// evidence of no network, so it fails open, like an empty relay list.
nonisolated struct RoutedRelayHostProbe: RelayHostReachabilityProbing {
    let base: any RelayHostReachabilityProbing
    var probesDirectly: @Sendable () -> Bool = { !HostNetworkRoute.keepsDirectConnectionsOff() }

    func canReachAnyHost(_ endpoints: [RelayHostEndpoint]) async -> Bool {
        guard probesDirectly() else { return true }
        return await base.canReachAnyHost(endpoints)
    }
}
