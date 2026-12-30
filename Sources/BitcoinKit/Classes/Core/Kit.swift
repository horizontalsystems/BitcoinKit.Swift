import BitcoinCore
import Foundation
import HdWalletKit
import Hodler
import HsToolKit

public class Kit: AbstractKit {
    private static let heightInterval = 2016 // Default block count in difficulty change circle ( Bitcoin )
    private static let targetSpacing = 10 * 60 // Time to mining one block ( 10 min. Bitcoin )
    private static let maxTargetBits = 0x1D00_FFFF // Initially and max. target difficulty for blocks

    private static let name = "BitcoinKit"

    public enum NetworkType: String, CaseIterable {
        case mainNet, testNet, regTest

        var network: INetwork {
            switch self {
            case .mainNet:
                return MainNet()
            case .testNet:
                return TestNet()
            case .regTest:
                return RegTest()
            }
        }
    }

    public weak var delegate: BitcoinCoreDelegate? {
        didSet {
            bitcoinCore.delegate = delegate
        }
    }

    private init(extendedKey: HDExtendedKey?, watchAddressPublicKey: WatchAddressPublicKey?, publicKeySource: IHDPublicKeySource? = nil, inputSigner: ITransactionInputSigner? = nil, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network
        let logger = logger ?? Logger(minLogLevel: .verbose)
        let databaseFilePath = try DirectoryHelper.directoryURL(for: Kit.name).appendingPathComponent(Kit.databaseFileName(walletId: walletId, networkType: networkType, purpose: purpose, syncMode: syncMode)).path
        let storage = try GrdbStorage(databaseFilePath: databaseFilePath)
        let checkpoint = try Checkpoint.resolveCheckpoint(network: network, syncMode: syncMode, storage: storage)
        let apiSyncStateManager = ApiSyncStateManager(storage: storage, restoreFromApi: network.syncableFromApi && syncMode != BitcoinCore.SyncMode.full)

        let apiTransactionProvider: IApiTransactionProvider?
        switch networkType {
        case .mainNet:
            let hsBlockHashFetcher = HsBlockHashFetcher(hsUrl: "https://api.blocksdecoded.com/v1/blockchains/bitcoin", logger: logger)

            if case .blockchair = syncMode {
                let blockchairApi = BlockchairApi(chainId: network.blockchairChainId, logger: logger)
                let blockchairBlockHashFetcher = BlockchairBlockHashFetcher(blockchairApi: blockchairApi)
                let blockHashFetcher = BlockHashFetcher(hsFetcher: hsBlockHashFetcher, blockchairFetcher: blockchairBlockHashFetcher, checkpointHeight: checkpoint.block.height)

                apiTransactionProvider = BlockchairTransactionProvider(blockchairApi: blockchairApi, blockHashFetcher: blockHashFetcher)
//                    let blockchainComProvider = BlockchainComApi(url: "https://blockchain.info", blockHashFetcher: blockHashFetcher, logger: logger)
//                    apiTransactionProvider = BiApiBlockProvider(restoreProvider: blockchainComProvider, syncProvider: blockchairProvider, apiSyncStateManager: apiSyncStateManager)
            } else {
                apiTransactionProvider = BlockchainComApi(url: "https://blockchain.info", blockHashFetcher: hsBlockHashFetcher, logger: logger)
            }
        case .testNet:
            apiTransactionProvider = BCoinApi(url: "https://btc-testnet.horizontalsystems.xyz/api", logger: logger)
        case .regTest:
            apiTransactionProvider = nil
        }

        let paymentAddressParser = PaymentAddressParser(validScheme: "bitcoin", removeScheme: true)
        let bitcoinCoreBuilder = BitcoinCoreBuilder(logger: logger)

        let difficultyEncoder = DifficultyEncoder()

        let blockValidatorSet = BlockValidatorSet()
        blockValidatorSet.add(blockValidator: ProofOfWorkValidator(difficultyEncoder: difficultyEncoder))

        let blockValidatorChain = BlockValidatorChain()
        let blockHelper = BlockValidatorHelper(storage: storage)

        switch networkType {
        case .mainNet:
            blockValidatorChain.add(blockValidator: LegacyDifficultyAdjustmentValidator(encoder: difficultyEncoder, blockValidatorHelper: blockHelper, heightInterval: Kit.heightInterval, targetTimespan: Kit.heightInterval * Kit.targetSpacing, maxTargetBits: Kit.maxTargetBits))
            blockValidatorChain.add(blockValidator: BitsValidator())
        case .regTest, .testNet:
            blockValidatorChain.add(blockValidator: LegacyDifficultyAdjustmentValidator(encoder: difficultyEncoder, blockValidatorHelper: blockHelper, heightInterval: Kit.heightInterval, targetTimespan: Kit.heightInterval * Kit.targetSpacing, maxTargetBits: Kit.maxTargetBits))
            blockValidatorChain.add(blockValidator: LegacyTestNetDifficultyValidator(blockHelper: blockHelper, heightInterval: Kit.heightInterval, targetSpacing: Kit.targetSpacing, maxTargetBits: Kit.maxTargetBits))
        }

        blockValidatorSet.add(blockValidator: blockValidatorChain)

        let blockMedianTimeHelper: BlockMedianTimeHelper
        if case .blockchair = syncMode {
            blockMedianTimeHelper = BlockMedianTimeHelper(storage: storage, approximate: true)
        } else {
            blockMedianTimeHelper = BlockMedianTimeHelper(storage: storage, approximate: false)
        }
        let hodler = HodlerPlugin(addressConverter: bitcoinCoreBuilder.addressConverter, blockMedianTimeHelper: blockMedianTimeHelper, publicKeyStorage: storage)

        let bitcoinCore = try bitcoinCoreBuilder
            .set(network: network)
            .set(apiTransactionProvider: apiTransactionProvider)
            .set(checkpoint: checkpoint)
            .set(apiSyncStateManager: apiSyncStateManager)
            .set(paymentAddressParser: paymentAddressParser)
            .set(walletId: walletId)
            .set(confirmationsThreshold: confirmationsThreshold)
            .set(peerSize: 10)
            .set(syncMode: syncMode)
            .set(storage: storage)
            .set(blockValidator: blockValidatorSet)
            .add(plugin: hodler)
            .set(purpose: purpose)
            .set(extendedKey: extendedKey)
            .set(watchAddressPublicKey: watchAddressPublicKey)
            .set(publicKeySource: publicKeySource)
            .set(inputSigner: inputSigner)
            .build()

        super.init(bitcoinCore: bitcoinCore, network: network)

        if purpose == .bip44 {
            bitcoinCore.add(restoreKeyConverter: hodler)
        }
    }

    @available(*, deprecated, message: "Use init(publicKeySource:inputSigner:purpose:walletId:syncMode:networkType:confirmationsThreshold:logger:), which keeps the seed out of the kit.")
    public convenience init(seed: Data, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let version: HDExtendedKeyVersion
        switch purpose {
        case .bip44: version = .xprv
        case .bip49: version = .yprv
        case .bip84: version = .zprv
        case .bip86: version = .xprv
        }
        let masterPrivateKey = HDPrivateKey(seed: seed, xPrivKey: version.rawValue)

        try self.init(extendedKey: .private(key: masterPrivateKey),
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)
    }

    /// A wallet whose private keys stay outside the kit. `publicKeySource` supplies the account-level extended public keys
    /// (`m/purpose'/coin'/account'`) and `inputSigner` signs the transactions the kit builds; without a signer the kit is read-only.
    /// The key of account 0 must be available from the source when the kit is created. The kit discovers the same accounts, stores
    /// the same public keys and opens the same database as one created with `init(seed:)` for the same wallet.
    ///
    /// The keys of the source and the signer must belong to `purpose` and to the coin type of `networkType`; the kit cannot verify it.
    /// The kit retains both objects: a source that refers back to the kit, to call `publicKeysUpdated()`, must hold it weakly.
    /// `IHDPublicKeySource` documents where its methods are called from. With a signer only the async send methods work.
    public convenience init(publicKeySource: IHDPublicKeySource, inputSigner: ITransactionInputSigner?, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        try self.init(extendedKey: nil, watchAddressPublicKey: nil,
                      publicKeySource: publicKeySource,
                      inputSigner: inputSigner,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        addConverters(purpose: purpose)
    }

    /// A wallet of an extended key. An account-level public key (`m/purpose'/coin'/account'`) makes a single-account kit: read-only
    /// without `inputSigner`, able to send with it. The kit retains the signer; with a signer only the async send methods work.
    ///
    /// - Note: A private `extendedKey` still works as before, but prefer keeping it outside the kit. For a master private key use
    ///   `init(publicKeySource:inputSigner:...)`, which discovers the same accounts. For an account-level private key pass its public
    ///   key with an `inputSigner`. Do not open the database of a wallet created from a seed, a master key or a public key source
    ///   with an account-level key under the same `walletId`: the keys of its other accounts would be used as this account's.
    public convenience init(extendedKey: HDExtendedKey, inputSigner: ITransactionInputSigner? = nil, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        try self.init(extendedKey: extendedKey, watchAddressPublicKey: nil,
                      inputSigner: inputSigner,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        addConverters(purpose: purpose)
    }

    private func addConverters(purpose: Purpose) {
        let scriptConverter = ScriptConverter()
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)
        let base58AddressConverter = Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash)

        bitcoinCore.prepend(addressConverter: bech32AddressConverter)

        switch purpose {
        case .bip44:
            bitcoinCore.add(restoreKeyConverter: Bip44RestoreKeyConverter(addressConverter: base58AddressConverter))
            bitcoinCore.add(restoreKeyConverter: Bip49RestoreKeyConverter(addressConverter: base58AddressConverter))
            bitcoinCore.add(restoreKeyConverter: Bip84RestoreKeyConverter(addressConverter: bech32AddressConverter))
        case .bip49:
            bitcoinCore.add(restoreKeyConverter: Bip49RestoreKeyConverter(addressConverter: base58AddressConverter))
        case .bip84:
            bitcoinCore.add(restoreKeyConverter: Bip84RestoreKeyConverter(addressConverter: bech32AddressConverter))
        case .bip86:
            bitcoinCore.add(restoreKeyConverter: Bip86RestoreKeyConverter(addressConverter: bech32AddressConverter))
        }
    }

    public convenience init(watchAddress: String, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network
        let scriptConverter = ScriptConverter()
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)
        let base58AddressConverter = Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash)
        let parserChain = AddressConverterChain()
        parserChain.prepend(addressConverter: base58AddressConverter)
        parserChain.prepend(addressConverter: bech32AddressConverter)

        let address = try parserChain.convert(address: watchAddress)
        let publicKey = try WatchAddressPublicKey(data: address.lockingScriptPayload, scriptType: address.scriptType)

        try self.init(extendedKey: nil, watchAddressPublicKey: publicKey,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        bitcoinCore.prepend(addressConverter: bech32AddressConverter)

        switch purpose {
        case .bip44:
            bitcoinCore.add(restoreKeyConverter: Bip44RestoreKeyConverter(addressConverter: base58AddressConverter))
        case .bip49:
            bitcoinCore.add(restoreKeyConverter: Bip49RestoreKeyConverter(addressConverter: base58AddressConverter))
        case .bip84:
            bitcoinCore.add(restoreKeyConverter: Bip84RestoreKeyConverter(addressConverter: bech32AddressConverter))
        case .bip86:
            bitcoinCore.add(restoreKeyConverter: Bip86RestoreKeyConverter(addressConverter: bech32AddressConverter))
        }
    }
}

extension Kit {
    public static func clear(exceptFor walletIdsToExclude: [String] = []) throws {
        try DirectoryHelper.removeAll(inDirectory: Kit.name, except: walletIdsToExclude)
    }

    private static func databaseFileName(walletId: String, networkType: NetworkType, purpose: Purpose, syncMode: BitcoinCore.SyncMode) -> String {
        "\(walletId)-\(networkType.rawValue)-\(purpose.description)-\(syncMode)"
    }
    
    private static func addressConverter(purpose: Purpose, network: INetwork) -> AddressConverterChain {
        let addressConverter = AddressConverterChain()
        switch purpose {
        case .bip44, .bip49:
            addressConverter.prepend(addressConverter: Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash))
        case .bip84, .bip86:
            let scriptConverter = ScriptConverter()
            addressConverter.prepend(addressConverter: SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter))
        }
        return addressConverter
    }

    public static func firstAddress(seed: Data, purpose: Purpose, networkType: NetworkType = .mainNet) throws -> Address {
        let network = networkType.network

        return try BitcoinCore.firstAddress(
            seed: seed,
            purpose: purpose,
            network: network,
            addressCoverter: addressConverter(purpose: purpose, network: network)
        )
    }
    
    public static func firstAddress(extendedKey: HDExtendedKey, purpose: Purpose, networkType: NetworkType = .mainNet) throws -> Address {
        let network = networkType.network
        
        return try BitcoinCore.firstAddress(
            extendedKey: extendedKey,
            purpose: purpose,
            network: network,
            addressCoverter: addressConverter(purpose: purpose, network: network)
        )
    }

    /// The first receive address of the account whose extended public key (`m/purpose'/coin'/account'`) is given.
    /// Throws for a key of another level.
    public static func firstAddress(accountPublicKey: HDPublicKey, purpose: Purpose, networkType: NetworkType = .mainNet) throws -> Address {
        let extendedKey = HDExtendedKey.public(key: accountPublicKey)

        guard extendedKey.derivedType == .account else {
            throw BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: 0)
        }

        return try firstAddress(extendedKey: extendedKey, purpose: purpose, networkType: networkType)
    }
}
