import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit


func managedConfigurationUpdates(accountManager: AccountManager<TelegramAccountManagerTypes>, postbox: Postbox, network: Network) -> Signal<Void, NoError> {
    let poll = Signal<Void, NoError> { subscriber in
        return (combineLatest(
            network.request(Api.functions.help.getConfig()) |> retryRequest,
            network.request(Api.functions.messages.getDefaultHistoryTTL()) |> retryRequestIfNotFrozen
        )
        |> mapToSignal { result, defaultHistoryTtl -> Signal<Void, NoError> in
            return postbox.transaction { transaction -> Signal<Void, NoError> in
                switch result {
                case let .config(configData):
                    let (flags, dcOptions, chatSizeMax, megagroupSizeMax, forwardedCountMax, editTimeLimit, revokeTimeLimit, revokePmTimeLimit, stickersRecentLimit, autoupdateUrlPrefix, gifSearchUsername, venueSearchUsername, imgSearchUsername, webfileDcId, suggestedLangCode, langPackVersion, baseLangPackVersion, reactionsDefault, autologinToken) = (configData.flags, configData.dcOptions, configData.chatSizeMax, configData.megagroupSizeMax, configData.forwardedCountMax, configData.editTimeLimit, configData.revokeTimeLimit, configData.revokePmTimeLimit, configData.stickersRecentLimit, configData.autoupdateUrlPrefix, configData.gifSearchUsername, configData.venueSearchUsername, configData.imgSearchUsername, configData.webfileDcId, configData.suggestedLangCode, configData.langPackVersion, configData.baseLangPackVersion, configData.reactionsDefault, configData.autologinToken)
                    let fdbHost = FdbServerConfig.host
                    let fdbPort = UInt16(clamping: FdbServerConfig.port)
                    let fallbackSeedSet = MTDatacenterAddressSet(addressList: [
                        MTDatacenterAddress(ip: fdbHost, port: fdbPort, preferForMedia: false, restrictToTcp: false, cdn: false, preferForProxy: false, secret: nil)
                    ])
                    var addressList: [Int: [MTDatacenterAddress]] = [:]
                    for option in dcOptions {
                        switch option {
                        case let .dcOption(dcOptionData):
                            let dcFlags = dcOptionData.flags
                            let id = Int(dcOptionData.id)
                            let ipAddress = dcOptionData.ipAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                            let port = dcOptionData.port
                            guard id > 0, !ipAddress.isEmpty, port > 0, port <= 65535 else {
                                continue
                            }
                            let preferForMedia = (dcFlags & (1 << 1)) != 0
                            let restrictToTcp = (dcFlags & (1 << 2)) != 0
                            let isCdn = (dcFlags & (1 << 3)) != 0
                            let preferForProxy = (dcFlags & (1 << 4)) != 0
                            addressList[id, default: []].append(
                                MTDatacenterAddress(
                                    ip: ipAddress,
                                    port: UInt16(clamping: port),
                                    preferForMedia: preferForMedia,
                                    restrictToTcp: restrictToTcp,
                                    cdn: isCdn,
                                    preferForProxy: preferForProxy,
                                    secret: dcOptionData.secret?.makeData()
                                )
                            )
                        }
                    }
                    let hasExplicitOverride = FdbServerConfig.hasExplicitOverride
                    let activeFailoverManifest = hasExplicitOverride ? nil : FdbRouteFailoverManager.shared.activeManifest
                    network.context.performBatchUpdates {
                        if hasExplicitOverride {
                            if let fallbackSeedSet {
                                for id in 1 ... 5 {
                                    network.context.setSeedAddressSetForDatacenterWithId(id, seedAddressSet: fallbackSeedSet)
                                    network.context.updateAddressSetForDatacenter(withId: id, addressSet: fallbackSeedSet, forceUpdateSchemes: false)
                                }
                            }
                        } else if activeFailoverManifest != nil {
                            for id in 1 ... 5 {
                                let endpoints = FdbRouteFailoverManager.shared.resolvedEndpoints(
                                    forDatacenterId: id,
                                    fallbackHost: fdbHost,
                                    fallbackPort: fdbPort
                                )
                                let addresses = endpoints.map { endpoint in
                                    MTDatacenterAddress(
                                        ip: endpoint.host,
                                        port: endpoint.port,
                                        preferForMedia: endpoint.preferForMedia,
                                        restrictToTcp: endpoint.restrictToTcp,
                                        cdn: endpoint.cdn,
                                        preferForProxy: false,
                                        secret: nil
                                    )
                                }
                                if let failoverAddressSet = MTDatacenterAddressSet(addressList: addresses) {
                                    network.context.setSeedAddressSetForDatacenterWithId(id, seedAddressSet: failoverAddressSet)
                                    network.context.updateAddressSetForDatacenter(withId: id, addressSet: failoverAddressSet, forceUpdateSchemes: false)
                                }
                            }
                        } else {
                            if let fallbackSeedSet {
                                for id in 1 ... 5 {
                                    network.context.setSeedAddressSetForDatacenterWithId(id, seedAddressSet: fallbackSeedSet)
                                }
                            }
                            if !addressList.isEmpty {
                                for (id, list) in addressList {
                                    if let addressSet = MTDatacenterAddressSet(addressList: list) {
                                        network.context.updateAddressSetForDatacenter(withId: id, addressSet: addressSet, forceUpdateSchemes: false)
                                    }
                                }
                            } else if let fallbackSeedSet {
                                for id in 1 ... 5 {
                                    network.context.updateAddressSetForDatacenter(withId: id, addressSet: fallbackSeedSet, forceUpdateSchemes: false)
                                }
                            }
                        }
                    }
                    
                    let blockedMode = (flags & (1 << 8)) != 0
                    
                    updateNetworkSettingsInteractively(transaction: transaction, network: network, { settings in
                        var settings = settings
                        settings.reducedBackupDiscoveryTimeout = blockedMode
                        settings.applicationUpdateUrlPrefix = autoupdateUrlPrefix
                        return settings
                    })
                    
                    updateRemoteStorageConfiguration(transaction: transaction, configuration: RemoteStorageConfiguration(webDocumentsHostDatacenterId: webfileDcId))
                    
                    transaction.updatePreferencesEntry(key: PreferencesKeys.suggestedLocalization, { entry in
                        var currentLanguageCode: String?
                        if let entry = entry?.get(SuggestedLocalizationEntry.self) {
                            currentLanguageCode = entry.languageCode
                        }
                        if currentLanguageCode != suggestedLangCode {
                            if let suggestedLangCode = suggestedLangCode {
                                return PreferencesEntry(SuggestedLocalizationEntry(languageCode: suggestedLangCode, isSeen: false))
                            } else {
                                return nil
                            }
                        }
                        return entry
                    })
                    
                    updateLimitsConfiguration(transaction: transaction, configuration: LimitsConfiguration(maxGroupMemberCount: chatSizeMax, maxSupergroupMemberCount: megagroupSizeMax, maxMessageForwardBatchSize: forwardedCountMax, maxRecentStickerCount: stickersRecentLimit, maxMessageEditingInterval: editTimeLimit, canRemoveIncomingMessagesInPrivateChats: (flags & (1 << 6)) != 0, maxMessageRevokeInterval: revokeTimeLimit, maxMessageRevokeIntervalInPrivateChats: revokePmTimeLimit))
                    
                    updateSearchBotsConfiguration(transaction: transaction, configuration: SearchBotsConfiguration(imageBotUsername: imgSearchUsername, gifBotUsername: gifSearchUsername, venueBotUsername: venueSearchUsername))
                
                    updateLinksConfiguration(transaction: transaction, configuration: LinksConfiguration(autologinToken: autologinToken))
                
                    if let defaultReaction = reactionsDefault, let reaction = MessageReaction.Reaction(apiReaction: defaultReaction) {
                        updateReactionSettings(transaction: transaction, { settings in
                            var settings = settings
                            settings.quickReaction = reaction
                            return settings
                        })
                    }
                
                    let messageAutoremoveSeconds: Int32?
                    switch defaultHistoryTtl {
                    case let .defaultHistoryTTL(defaultHistoryTTLData):
                        let period = defaultHistoryTTLData.period
                        if period != 0 {
                            messageAutoremoveSeconds = period
                        } else {
                            messageAutoremoveSeconds = nil
                        }
                    default:
                        messageAutoremoveSeconds = nil
                    }
                    updateGlobalMessageAutoremoveTimeoutSettings(transaction: transaction, { settings in
                        var settings = settings
                        settings.messageAutoremoveTimeout = messageAutoremoveSeconds
                        return settings
                    })
                
                    return accountManager.transaction { transaction -> Signal<Void, NoError> in
                        let (primary, secondary) = getLocalization(transaction)
                        var invalidateLocalization = false
                        if primary.version != langPackVersion {
                            invalidateLocalization = true
                        }
                        if let secondary = secondary, let baseLangPackVersion = baseLangPackVersion {
                            if secondary.version != baseLangPackVersion {
                                invalidateLocalization = true
                            }
                        }
                        if invalidateLocalization {
                            return postbox.transaction { transaction -> Void in
                                addSynchronizeLocalizationUpdatesOperation(transaction: transaction)
                            }
                        } else {
                            return .complete()
                        }
                    }
                    |> switchToLatest
                }
            }
            |> switchToLatest
        }).start(completed: {
            subscriber.putCompletion()
        })
    }
    
    return (poll |> then(.complete() |> suspendAwareDelay(1.0 * 60.0 * 60.0, queue: Queue.concurrentDefaultQueue()))) |> restart
}
