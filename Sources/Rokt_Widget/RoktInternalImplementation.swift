import Foundation
import UIKit
import AppTrackingTransparency
import RoktContracts
internal import DcuiSchema
internal import RoktUXHelper

class RoktInternalImplementation {
    private static let initDiagnosticCode = "[INIT]"
    private static let executeDiagnosticCode = "[EXECUTE]"
    private static let trackingConsentDiagnosticCode = "[TRACKINGCONSENT]"
    private static let notInitializedDiagnosticCode = "[NOT_INITIALIZED]"
    private static let cacheHitDiagnosticCode = "[CACHE_HIT]"
    private static let cacheHitMessage = "Cache hit for view - %@"
    private static let urlOpenErrorDomain = "com.rokt.sdk.url"
    private static let urlOpenErrorCode = 1
    private static let urlOpenErrorDescription = "The destination URL could not be opened."
    // Public-API-usage diagnostics (INFO severity). Keep this a small, bounded set of codes.
    static let apiInitCode = "[API_INIT]"
    static let apiInitMParticleCode = "[API_INIT_MPARTICLE]"
    static let apiSelectPlacementsCode = "[API_SELECT_PLACEMENTS]"
    static let apiLayoutCode = "[API_LAYOUT]"
    static let apiSelectShoppableAdsCode = "[API_SELECT_SHOPPABLE_ADS]"
    static let apiPurchaseFinalizedCode = "[API_PURCHASE_FINALIZED]"
    static let apiEventsCode = "[API_EVENTS]"
    static let apiGlobalEventsCode = "[API_GLOBAL_EVENTS]"
    static let apiCloseCode = "[API_CLOSE]"
    static let apiRegisterPaymentExtensionCode = "[API_REGISTER_PAYMENT_EXTENSION]"
    static let apiSetCustomBaseURLCode = "[API_SET_CUSTOM_BASE_URL]"
    static let apiSetFrameworkTypeCode = "[API_SET_FRAMEWORK_TYPE]"
    static let apiGetSessionIdCode = "[API_GET_SESSION_ID]"
    static let apiSetSessionIdCode = "[API_SET_SESSION_ID]"
    static let apiClearSessionCode = "[API_CLEAR_SESSION]"
    static let apiHandleURLCallbackCode = "[API_HANDLE_URL_CALLBACK]"
    static let apiSetPayPalRedirectSchemeCode = "[API_SET_PAYPAL_REDIRECT_SCHEME]"
    static let apiSetPrivacyControlCode = "[API_SET_PRIVACY_CONTROL]"
    private static let maxPendingApiLogs = 10
    private static let initFailedError = "INIT_FAILED"
    private static let initInProgressError = "INIT_IN_PROGRESS"
    private static let initTimeoutError = "INIT_WAIT_TIMEOUT"
    private static let executeInProgressError = "EXECUTE_IN_PROGRESS"
    private static let pageChangedError = "PAGE_CHANGED"
    private static let fontFailedError = "FONT_FAILED"
    private static let initWaitDefaultTimeoutSeconds: TimeInterval = 3
    private static let trackingConsentError = "tracking consent not authorised"
    // A failed init is tried again after these waits: a quick one to ride out a blip, then longer ones, so an app
    // that starts without a usable network (a tunnel, a lift, a weak signal) recovers by itself instead of staying
    // uninitialised until the process restarts. Each wait is stretched by up to `initRetryJitterFraction` so devices
    // that failed together do not all come back together.
    private static let initRetryDelaysSeconds: [TimeInterval] = [10, 30, 60, 150]
    private static let initRetryJitterFraction = 0.25
    // The first try fails fast so a dead network is noticed quickly; a retry gets longer so a slow link can get through.
    private static let initFirstAttemptTimeout: TimeInterval = 10
    private static let initRetryAttemptTimeout: TimeInterval = 30
    // A repeat `initWith` that finds a retry waiting runs it at once, but never sooner than this after the last failure,
    // so a host that calls it in a loop cannot cause a burst of requests.
    private static let minimumInitRetryGap: TimeInterval = 15
    private static let requestTimeoutStatusCode = 408
    private static let rateLimitedStatusCode = 429
    private static let cacheDurationKey = "cacheDuration"
    private static let cacheAttributesKey = "cacheAttributeKeys"
    static let missingForwardPaymentPriceReason = "Missing price on forward-payment event"
    static let unknownForwardPaymentFailureReason = "Unknown failure reason"
    static let defaultTimeoutMilliseconds: Double = 9000
    static let defaultFontTimeoutSeconds: Double = 30
    static let defaultDelay: Double = 1000
    private static let builtInPayPalMissingRedirectSchemeMessage =
        "Rokt: Built-in PayPal device pay requires Rokt.setBuiltInPayPalRedirectURLScheme(_:) "
            + "with a bare URL scheme registered in Info.plist (CFBundleURLTypes / CFBundleURLSchemes)."

    var roktTagId: String?
    // The init that is running or waiting to be retried. A repeat `initWith` for the same tag id joins it, or runs the
    // waiting retry now. `initWith` can be called from any thread, so everything about an init attempt is read and
    // written under the lock: which attempt owns the episode (so a superseded attempt's completion is ignored), how many
    // retries have been scheduled, and which retry is waiting.
    private struct InitEpisode {
        let tagId: String
        let startTime: Date
        // The attempt that owns the episode now. Each attempt is given its own, so a completion from any earlier one is
        // recognised as stale.
        var generation: Int
        var retriesScheduled: Int
        var requestInFlight: Bool
        var lastFailureAt: Date?
        // Identifies the retry that is waiting. Whichever of the timer and a repeat `initWith` takes it first runs
        // that retry, and the other finds it gone.
        var waitingRetryToken: Int?
    }
    private struct InitAttempt {
        let generation: Int
        // 0 for the first try, then the number of the retry.
        let number: Int
    }
    private enum InitClaim {
        case start(InitAttempt)
        case join
        case runWaitingRetry(InitAttempt, startTime: Date)
    }
    private let initEpisodeLock = NSLock()
    private var activeInitEpisode: InitEpisode?
    private var lastInitGeneration = 0
    private var lastWaitingRetryToken = 0
    private struct PendingInitExecute {
        let id: UUID
        let tagId: String?
        let initGeneration: Int
        let expectedSessionGeneration: UInt64?
        let currentSessionGeneration: UInt64
        let viewName: String?
        let attributes: [String: String]
        let placements: [String: RoktEmbeddedView]?
        let config: RoktConfig?
        let placementOptions: RoktPlacementOptions?
        let onRoktEvent: ((RoktEvent) -> Void)?
        let swiftUiLayout: LayoutLoader?
        let swiftUiLayoutIsReplaceable: Bool
        let deadline: Date
        let hadCapturedPage: Bool
        weak var capturedTopViewController: UIViewController?
        let timeoutWorkItem: DispatchWorkItem
    }
    private enum InitWaitEnqueueResult {
        case queued
        case initializedNow
        case notWaiting
        case timedOut
        case duplicateHeld
    }
    private let pendingInitExecutesLock = NSLock()
    private var pendingInitExecutes: [PendingInitExecute] = []
    internal var initWaitTimeoutSeconds: TimeInterval = initWaitDefaultTimeoutSeconds
    internal var currentTopViewControllerProvider: () -> UIViewController? = { UIApplication.topViewController() }
    internal var currentDateProvider: () -> Date = { Date() }
    let sessionManager: SessionManager
    var attributes = [String: String]()
    var isInitialized = false
    var isInitFailedForFont = false
    private(set) var frameworkType: RoktFrameworkType = .iOS
    private var _privacyControl: RoktPrivacyControl?
    private var _privacyGeneration: UInt64 = 0
    private var hasExecutedInSession = false
    private let privacyControlLock = NSLock()
    var privacyControl: RoktPrivacyControl? {
        privacyControlLock.withLock { _privacyControl }
    }
    internal var privacyGeneration: UInt64 {
        privacyControlLock.withLock { _privacyGeneration }
    }

    private var _placementPageStore: PlacementPageStore?
    private let storeExecuteStateLock = NSLock()
    private var storeExecuteIds: Set<String> = []
    private var storeExecuteAttributes: [String: [String: String]] = [:]
    private var storePlatformEventGraceIds: Set<String> = []
    private var storePlatformEventGraceWorkItems: [String: DispatchWorkItem] = [:]
    private var pendingStoreCleanupAfterPurchaseIds: Set<String> = []
    private var storePurchaseGraceIds: Set<String> = []
    private var pendingPurchaseContextByExecuteId: [String: (layoutId: String, catalogItemId: String)] = [:]

    private static let instantPurchaseFinalizationEventTypes: Set<String> = [
        "cart_item_instant_purchase",
        "cart_item_instant_purchase_failure",
        "instant_purchase_dismissal"
    ]

    @MainActor
    internal var placementPageStore: PlacementPageStore {
        if let existing = _placementPageStore {
            return existing
        }
        let store = PlacementPageStore(implementation: self)
        _placementPageStore = store
        return store
    }

    private func isStoreExecute(_ executeId: String) -> Bool {
        storeExecuteStateLock.withLock { storeExecuteIds.contains(executeId) }
    }

    private func isStoreExecuteOrDraining(_ executeId: String) -> Bool {
        storeExecuteStateLock.withLock {
            storeExecuteIds.contains(executeId)
                || storePlatformEventGraceIds.contains(executeId)
                || pendingStoreCleanupAfterPurchaseIds.contains(executeId)
                || storePurchaseGraceIds.contains(executeId)
        }
    }

    private enum StorePlatformEventRoute {
        case none
        case all
        case purchaseFinalizationOnly
    }

    private func storePlatformEventRoute(for executeId: String) -> StorePlatformEventRoute {
        storeExecuteStateLock.withLock {
            if storeExecuteIds.contains(executeId) || storePlatformEventGraceIds.contains(executeId) {
                return .all
            }
            if pendingStoreCleanupAfterPurchaseIds.contains(executeId)
                || storePurchaseGraceIds.contains(executeId) {
                return .purchaseFinalizationOnly
            }
            return .none
        }
    }

    private func filterPurchaseFinalizationEvents(in payload: [String: Any]) -> [String: Any]? {
        guard let events = payload["events"] as? [[String: Any]] else { return nil }
        let allowed = events.filter { event in
            guard let eventType = event["event_type"] as? String else { return false }
            return Self.instantPurchaseFinalizationEventTypes.contains(eventType)
        }
        guard !allowed.isEmpty else { return nil }
        var filtered = payload
        filtered["events"] = allowed
        return filtered
    }

    private func storeAttributes(for executeId: String) -> [String: String]? {
        storeExecuteStateLock.withLock { storeExecuteAttributes[executeId] }
    }

    internal func registerStoreExecuteState(
        _ executeId: String,
        attributes: [String: String]
    ) {
        let cancelledWorkItem: DispatchWorkItem? = storeExecuteStateLock.withLock {
            storeExecuteIds.insert(executeId)
            storeExecuteAttributes[executeId] = attributes
            storePlatformEventGraceIds.remove(executeId)
            pendingStoreCleanupAfterPurchaseIds.remove(executeId)
            storePurchaseGraceIds.remove(executeId)
            pendingPurchaseContextByExecuteId.removeValue(forKey: executeId)
            return storePlatformEventGraceWorkItems.removeValue(forKey: executeId)
        }
        cancelledWorkItem?.cancel()
    }

    internal func cleanupStoreExecuteState(
        for executeId: String,
        deferPlatformEventCleanup: Bool = false
    ) {
        removeEventHandler(for: executeId)

        let hasPendingPurchase = stateManager.getState(id: executeId)?.instantPurchaseInitiated == true
        // A close or page end keeps its grace window; the grace completion then waits for the purchase.
        if hasPendingPurchase && !deferPlatformEventCleanup {
            let cancelledWorkItem: DispatchWorkItem? = storeExecuteStateLock.withLock {
                storeExecuteIds.remove(executeId)
                storeExecuteAttributes.removeValue(forKey: executeId)
                storePlatformEventGraceIds.remove(executeId)
                pendingStoreCleanupAfterPurchaseIds.insert(executeId)
                return storePlatformEventGraceWorkItems.removeValue(forKey: executeId)
            }
            cancelledWorkItem?.cancel()
            return
        }

        if deferPlatformEventCleanup {
            let workItem = DispatchWorkItem { [weak self] in
                self?.completeStoreExecuteGraceCleanup(for: executeId)
            }
            let previousWorkItem: DispatchWorkItem? = storeExecuteStateLock.withLock {
                storeExecuteIds.remove(executeId)
                storeExecuteAttributes.removeValue(forKey: executeId)
                storePlatformEventGraceIds.insert(executeId)
                return storePlatformEventGraceWorkItems.updateValue(workItem, forKey: executeId)
            }
            previousWorkItem?.cancel()
            DispatchQueue.main.asyncAfter(
                deadline: .now() + eventHandlerGraceInterval,
                execute: workItem
            )
            return
        }

        let cancelledWorkItem: DispatchWorkItem? = storeExecuteStateLock.withLock {
            storeExecuteIds.remove(executeId)
            storeExecuteAttributes.removeValue(forKey: executeId)
            storePlatformEventGraceIds.remove(executeId)
            pendingStoreCleanupAfterPurchaseIds.remove(executeId)
            storePurchaseGraceIds.remove(executeId)
            pendingPurchaseContextByExecuteId.removeValue(forKey: executeId)
            return storePlatformEventGraceWorkItems.removeValue(forKey: executeId)
        }
        cancelledWorkItem?.cancel()
        stateManager.removeState(id: executeId)
    }

    private func completeStoreExecuteGraceCleanup(for executeId: String) {
        let hasPendingPurchase = stateManager.getState(id: executeId)?.instantPurchaseInitiated == true
        let shouldRemoveState = storeExecuteStateLock.withLock { () -> Bool in
            storePlatformEventGraceWorkItems.removeValue(forKey: executeId)
            let removedGeneral = storePlatformEventGraceIds.remove(executeId) != nil
            let removedPurchase = storePurchaseGraceIds.remove(executeId) != nil
            guard removedGeneral || removedPurchase else { return false }
            if removedGeneral && hasPendingPurchase {
                pendingStoreCleanupAfterPurchaseIds.insert(executeId)
                return false
            }
            pendingPurchaseContextByExecuteId.removeValue(forKey: executeId)
            return true
        }
        if shouldRemoveState {
            stateManager.removeState(id: executeId)
        }
    }

    private func finishDeferredStoreCleanupIfNeeded(for executeId: String) {
        let workItem = DispatchWorkItem { [weak self] in
            self?.completeStoreExecuteGraceCleanup(for: executeId)
        }
        let transition: (shouldCleanup: Bool, previousWorkItem: DispatchWorkItem?) =
            storeExecuteStateLock.withLock {
                pendingPurchaseContextByExecuteId.removeValue(forKey: executeId)
                guard pendingStoreCleanupAfterPurchaseIds.remove(executeId) != nil else {
                    return (false, nil)
                }
                storePurchaseGraceIds.insert(executeId)
                let previous = storePlatformEventGraceWorkItems.updateValue(workItem, forKey: executeId)
                return (true, previous)
            }
        guard transition.shouldCleanup else { return }
        transition.previousWorkItem?.cancel()
        removeEventHandler(for: executeId)
        stateManager.removeState(id: executeId)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + eventHandlerGraceInterval,
            execute: workItem
        )
    }

    private func wireStateManagerCallbacks() {
        (stateManager as? StateBagManager)?.onFinishInstantPurchase = { [weak self] executeId in
            self?.finishDeferredStoreCleanupIfNeeded(for: executeId)
        }
    }

    private func cancelPendingStoreExecuteCleanups() {
        let pendingWorkItems: [DispatchWorkItem] = storeExecuteStateLock.withLock {
            storePlatformEventGraceIds.removeAll()
            pendingStoreCleanupAfterPurchaseIds.removeAll()
            storePurchaseGraceIds.removeAll()
            pendingPurchaseContextByExecuteId.removeAll()
            let items = Array(storePlatformEventGraceWorkItems.values)
            storePlatformEventGraceWorkItems.removeAll()
            return items
        }
        pendingWorkItems.forEach { $0.cancel() }
    }

    private struct PurchaseFinalizationSnapshot {
        let contexts: [String: (layoutId: String, catalogItemId: String)]
        let activeStoreIds: Set<String>
        let drainingIds: Set<String>
    }

    private func findPurchaseFinalizationState(
        identifier: String,
        catalogItemId: String
    ) -> (any Bag)? {
        let snapshot = storeExecuteStateLock.withLock {
            PurchaseFinalizationSnapshot(
                contexts: pendingPurchaseContextByExecuteId,
                activeStoreIds: storeExecuteIds,
                drainingIds: pendingStoreCleanupAfterPurchaseIds
            )
        }

        // 1. Exact match on (layoutId, catalogItemId), preferring active executes over draining ones.
        let exactMatches = snapshot.contexts.filter {
            $0.value.layoutId == identifier && $0.value.catalogItemId == catalogItemId
        }.map(\.key)
        if let activeId = exactMatches.first(where: { !snapshot.drainingIds.contains($0) }),
           let state = stateManager.getState(id: activeId),
           state.instantPurchaseInitiated {
            return state
        }
        if let drainingId = exactMatches.first,
           let state = stateManager.getState(id: drainingId),
           state.instantPurchaseInitiated {
            return state
        }

        // 2. Match on layoutId alone.
        let layoutMatches = snapshot.contexts.filter { $0.value.layoutId == identifier }.map(\.key)
        if let activeId = layoutMatches.first(where: { !snapshot.drainingIds.contains($0) }),
           let state = stateManager.getState(id: activeId),
           state.instantPurchaseInitiated {
            return state
        }
        if let drainingId = layoutMatches.first,
           let state = stateManager.getState(id: drainingId),
           state.instantPurchaseInitiated {
            return state
        }

        // 3. Prefer an active store execute over a torn-down draining one if no UX context was recorded.
        for activeId in snapshot.activeStoreIds {
            if let state = stateManager.getState(id: activeId), state.instantPurchaseInitiated {
                return state
            }
        }

        return stateManager.find(where: \.instantPurchaseInitiated)
    }
    // Public-API logs that arrive before init (setCustomBaseURL / setFrameworkType). Held until init
    // sets `roktTagId`, then flushed — the diagnostics send needs the tag id for partner attribution.
    private var pendingApiLogs: [(code: String, info: [String: String])] = []
    private let pendingApiLogsLock = NSLock()
    var processedEvents: PlatformEventProcessor?
    var fontDiagnostics = FontDiagnosticsViewModel()
    // Feature flags
    var initFeatureFlags: InitFeatureFlags = InitFeatureFlags(roktTrackingStatus: true,
                                                              shouldLogFontHappyPath: false,
                                                              shouldUseFontRegisterWithUrl: false,
                                                              featureFlags: [:])
    var processedTimingsRequests: TimingsRequestProcessor?

    var stateManager: StateBagManaging = StateBagManager() {
        didSet {
            wireStateManagerCallbacks()
        }
    }

    // Layout schema version sent on init requests.
    private static var txnLayoutSchemaVersion: String {
        RoktUX.integrationInfo.integration.layoutSchemaVersion
            .split(separator: ".").prefix(2).joined(separator: ".")
    }
    // Test-only override for the init service factory; nil uses the real builder.
    var makeTxnInitServiceOverride: ((String, TimeInterval) -> TxnInitService)?
    var initRetryScheduler: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    // Test-only override for how the init diagnostics leave the SDK; the default posts them.
    var diagnosticsSender: (String, String, [String: Any]) -> Void = { message, callStack, additionalInfo in
        RoktAPIHelper.sendDiagnostics(message: message, callStack: callStack, additionalInfo: additionalInfo)
    }
    // Test-only override for the offers service factory; nil uses the real builder.
    var makeOffersServiceOverride: ((String) -> OffersService)?

    // Test-only override for the events service factory; nil uses the real builder.
    var makeTxnEventServiceOverride: ((String) -> TxnEventService)?
    private var pendingPayload: ExecutePayload?
    private var clientTimeoutMilliseconds: Double = RoktInternalImplementation.defaultTimeoutMilliseconds
    private var defaultLaunchDelayMilliseconds: Double = RoktInternalImplementation.defaultDelay
    private var isExecuting = false
    private var lastExecuteAccepted = false
    private let executeIdleObserversLock = NSLock()
    private struct ExecuteIdleObserver {
        let tagId: String?
        let sessionGeneration: UInt64
        let handler: () -> Void
    }

    private var _sessionGeneration: UInt64 = 0
    internal var sessionGeneration: UInt64 {
        executeIdleObserversLock.withLock { _sessionGeneration }
    }
    private var executeIdleObservers: [ExecuteIdleObserver] = []
    private var placements: [String: RoktEmbeddedView]?

    // Caching is disabled by default when no CacheConfig is provided to the Builder.
    var roktConfig: RoktConfig = RoktConfig.Builder().build()

    private let linkHandler: LinkHandler
    var sentEventHashes: ThreadSafeSet<String> = .init()
    // The sent-event hashes of the cached response currently in the cache, shared by every placement
    // rendered from it, so two renders of one response never persist diverging snapshots. The cache
    // holds one response at a time, so this holds at most one generation.
    private var cachedGenerationSentEventHashes: (generation: String, hashes: ThreadSafeSet<String>)?
    private let cachedGenerationSentEventHashesLock = NSLock()

    // Persists unsent event batches so an offline/rate-limited failure is replayed on the next init.
    // Test-only override; production always uses the default file-backed store.
    var txnPendingEventStore: TxnPendingEventStoring = TxnPendingEventStore()

    // Backing store for the txn session. Test-only override; production uses UserDefaults.
    var txnSessionStore: TxnSessionStore = UserDefaultsTxnSessionStore()

    // Set by clearSession, latched into cacheSuppressedForCurrentExecute at the start of the next
    // execute. A cache hit satisfies a placement without a network call, and the server is what
    // mints a session.
    private var mustBypassCacheOnNextExecute = false
    private var pendingCacheClearCount = 0
    private var cacheClearFailed = false

    // Suppresses the experience response read within one execute. View state (sentEventHashes, plugin
    // view states) is only read for the generation of the response being shown, so the fresh response
    // that follows starts without the previous customer's sent-event hashes and UI progress, even
    // while the asynchronous clearCache has not deleted their files yet.
    private var cacheSuppressedForCurrentExecute = false

    // Flushes buffered events when the app backgrounds so they are not lost in the debounce window.
    // periphery:ignore - held only for its side effect (registers the didEnterBackground observer); never read.
    private let eventFlushLifecycleObserver = EventFlushLifecycleObserver()

    // store callback for partner event integration
    private var roktEvent: ((RoktEvent) -> Void)?
    private var roktEventMap: [String: ((RoktEvent) -> Void)?] = [:]

    // Retained per execute because the state bag is torn down before the embedded view reports its
    // final height: LayoutCompleted/LayoutClosed unload the execute, and only then does the close
    // path emit a height of 0. Held past unload for a grace window so that emit still lands.
    private var eventHandlers: [String: (RoktEvent) -> Void] = [:]
    private let eventHandlersLock = NSLock()
    private let eventHandlerGraceInterval: TimeInterval = 0.5

    // Multicast: the mParticle kit and the host app both subscribe through Rokt.globalEvents,
    // so a single slot let whichever registered last silently unsubscribe the other.
    private var globalEventListeners: [(RoktEvent) -> Void] = []
    private let globalEventListenersLock = NSLock()

    // Debounce work items for EmbeddedSizeChanged. Keyed by execute as well as placement: a second
    // execute can render into the same location while the first is still on screen, and keying by
    // location alone let the older execute's collapse cancel the newer one's pending height.
    // Locked rather than confined to main, because initWith clears these on the caller's queue and
    // the public entry point does not promise a thread.
    private struct SizeChangeKey: Hashable {
        // periphery:ignore - read by the synthesized Hashable, not by code
        let executeId: String
        // periphery:ignore - read by the synthesized Hashable, not by code
        let placementName: String
    }

    private var sizeChangeWorkItems: [SizeChangeKey: DispatchWorkItem] = [:]
    private let sizeChangeWorkItemsLock = NSLock()
    private let sizeChangeDebounceInterval: TimeInterval = 0.1

    // to hold RoktLayout for SwiftUI integration
    private var _swiftUiExecuteLayout: Any?
    private var _swiftUiExecuteLayoutIsReplaceable = true

    private var swiftUiExecuteLayout: LayoutLoader? {
        return _swiftUiExecuteLayout as? LayoutLoader
    }

    // Payment orchestrator for Shoppable Ads
    private lazy var paymentOrchestrator = PaymentOrchestrator()

    // Exposes `PaymentOrchestrator` for unit tests that exercise built-in card forwarding.
    // periphery:ignore
    internal var paymentOrchestratorForTesting: PaymentOrchestrator { paymentOrchestrator }

    /// Bare URL scheme (no `://`) for built-in PayPal device-pay redirects: `\(scheme)://rokt-paypal-return` / `rokt-paypal-cancel`.
    /// Set via ``Rokt/setBuiltInPayPalRedirectURLScheme(_:)`` before PayPal device pay; required for that flow.
    private var builtInPayPalRedirectURLScheme: String?

    var isPaymentExtensionRegistered: Bool { paymentOrchestrator.hasRegisteredExtension }
    var availablePaymentMethods: [PaymentMethodType] {
        paymentOrchestrator.availablePaymentMethods(isBuiltInPayPalAvailable: builtInPayPalRedirectURLScheme != nil)
    }

    func close() {
        RoktAPIHelper.logApiCalled(Self.apiCloseCode)
        guard let window = UIApplication.shared.windows.filter({$0.isKeyWindow}).first,
              let rootViewController = window.rootViewController
        else {
            return
        }

        if #available(iOS 15.0, *),
           let roktVC = rootViewController.presentedViewController as? RoktUXSwiftUIViewController {
            roktVC.closeModal()
            // close modal
        }
    }

    /// Rokt private initializer. Only available for the singleton object `shared`.
    /// `sessionManager` is injectable so tests can use a scratch `UserDefaults` suite
    /// instead of writing session state into `.standard`.
    init(sessionManager: SessionManager? = nil, linkHandler: LinkHandler = LinkHandler()) {
        let managedSessionObjects = [RealTimeEventManager.shared]
        self.sessionManager = sessionManager ?? SessionManager(managedSessions: managedSessionObjects)
        self.linkHandler = linkHandler
        NetworkingHelper.updateTimeout(timeout: clientTimeoutMilliseconds/1000)
        wireStateManagerCallbacks()
    }

    func purchaseFinalized(identifier: String, catalogItemId: String, success: Bool) {
        RoktAPIHelper.logApiCalled(Self.apiPurchaseFinalizedCode, ["success": "\(success)"])
        guard let state = findPurchaseFinalizationState(
            identifier: identifier,
            catalogItemId: catalogItemId
        ),
        let uxHelper = state.uxHelper as? RoktUX else { return }
        uxHelper.instantPurchaseFinalized(
            layoutId: identifier,
            catalogItemId: catalogItemId,
            success: success
        )

        if !success {
            state.onRoktEvent?(RoktEvent.CartItemInstantPurchaseFailure(
                identifier: identifier,
                catalogItemId: catalogItemId,
                cartItemId: "",
                error: nil
            ))
        }
    }

    private func devicePayFinalized(executeId: String, layoutId: String, catalogItemId: String, success: Bool) {
        guard let state = stateManager.getState(id: executeId),
              let uxHelper = state.uxHelper as? RoktUX else { return }
        uxHelper.devicePayFinalized(layoutId: layoutId, catalogItemId: catalogItemId, success: success)
    }

    private func devicePayRetry(executeId: String, layoutId: String, catalogItemId: String) {
        guard let state = stateManager.getState(id: executeId),
              let uxHelper = state.uxHelper as? RoktUX else { return }
        uxHelper.devicePayRetry(layoutId: layoutId, catalogItemId: catalogItemId)
    }

    private func forwardPaymentFinalized(executeId: String,
                                         layoutId: String,
                                         catalogItemId: String,
                                         success: Bool,
                                         failureReason: String? = nil) {
        defer { stateManager.finishInstantPurchase(id: executeId) }
        guard let state = stateManager.getState(id: executeId),
              let uxHelper = state.uxHelper as? RoktUX else { return }
        uxHelper.forwardPaymentFinalized(
            layoutId: layoutId,
            catalogItemId: catalogItemId,
            success: success,
            failureReason: failureReason
        )
    }

    /// Map a UX-helper `Address` (from backend `TransactionData`) to the contracts
    /// `ContactAddress` shape expected by a `PaymentExtension`. Email is not part of
    /// `Address`, so it falls back to the partner-supplied `email` attribute.
    /// Returns `nil` if `address` is `nil`.
    func buildContactAddress(
        from address: RoktUXHelper.Address?,
        attributes fallbackAttributes: [String: String]? = nil
    ) -> ContactAddress? {
        guard let address else { return nil }
        let attrs = fallbackAttributes ?? attributes
        return ContactAddress(
            name: resolvedContactName(address.name, attributes: attrs),
            email: attrs["email"] ?? "",
            addressLine1: address.address1,
            addressLine2: address.address2,
            city: address.city,
            state: address.stateCode.isEmpty ? address.state : address.stateCode,
            postalCode: address.zip,
            country: address.countryCode.isEmpty ? address.country : address.countryCode
        )
    }

    /// Fallback: build a `ContactAddress` from partner-supplied attributes
    /// when `TransactionData` has no address. Returns `nil` if
    /// no address attributes were provided.
    func buildContactAddressFromAttributes(
        attributes fallbackAttributes: [String: String]? = nil
    ) -> ContactAddress? {
        let attrs = fallbackAttributes ?? attributes
        let line1 = attrs["shippingaddress1"] ?? ""
        guard !line1.isEmpty else { return nil }
        return ContactAddress(
            name: contactNameFromAttributes(attrs),
            email: attrs["email"] ?? "",
            addressLine1: line1,
            addressLine2: nonEmptyTrimmed(attrs["shippingaddress2"]),
            city: attrs["shippingcity"],
            state: attrs["shippingstate"],
            postalCode: attrs["shippingzipcode"],
            country: attrs["shippingcountry"]
        )
    }

    private func resolvedContactName(
        _ name: String,
        attributes fallbackAttributes: [String: String]? = nil
    ) -> String {
        if let trimmed = nonEmptyTrimmed(name) {
            return trimmed
        }

        return contactNameFromAttributes(fallbackAttributes)
    }

    private func contactNameFromAttributes(
        _ fallbackAttributes: [String: String]? = nil
    ) -> String {
        let attrs = fallbackAttributes ?? attributes
        return [attrs["firstname"], attrs["lastname"]]
            .compactMap(nonEmptyTrimmed)
            .joined(separator: " ")
    }

    private func nonEmptyTrimmed(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Configures the host app’s custom URL scheme for built-in PayPal return/cancel deep links.
    /// - Returns: `false` if a non-empty scheme is malformed, or not listed under `CFBundleURLSchemes` in `Info.plist`
    ///   when ``PayPalRedirectURLSchemeValidator/shouldValidateAgainstInfoPlist`` is `true` (see that property for XCTest / sample-app **DEBUG** exceptions).
    @discardableResult
    func setBuiltInPayPalRedirectURLScheme(_ scheme: String?) -> Bool {
        RoktAPIHelper.logApiCalled(
            Self.apiSetPayPalRedirectSchemeCode,
            ["hasScheme": "\(scheme?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)"]
        )
        guard let scheme, !scheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            builtInPayPalRedirectURLScheme = nil
            return true
        }
        let trimmed = scheme.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PayPalRedirectURLSchemeValidator.isValidBareScheme(trimmed) else {
            RoktLogger.shared.error(
                "Rokt: built-in PayPal redirect URL scheme must be a bare scheme (no \"://\" or path segments)."
            )
            return false
        }
        if PayPalRedirectURLSchemeValidator.shouldValidateAgainstInfoPlist,
           !PayPalRedirectURLSchemeValidator.isSchemeRegistered(trimmed, in: .main) {
            RoktLogger.shared.error(
                "Rokt: URL scheme '\(trimmed)' is not registered under CFBundleURLSchemes in Info.plist."
            )
            return false
        }
        builtInPayPalRedirectURLScheme = trimmed
        return true
    }

    func setFrameworkType(_ frameworkType: RoktFrameworkType) {
        self.frameworkType = frameworkType
        logApiCallBuffered(Self.apiSetFrameworkTypeCode, ["frameworkType": frameworkType.toString])
    }

    func setFrameworkType(_ frameworkType: RoktFrameworkType, wrapperSdkVersion: String) {
        self.frameworkType = frameworkType
        NetworkingHelper.updateMParticleWrapperSdkVersion(wrapperSdkVersion)
        logApiCallBuffered(
            Self.apiSetFrameworkTypeCode,
            [
                "frameworkType": frameworkType.toString,
                "wrapperSdkVersion": NetworkingHelper.shared.mParticleWrapperSdkVersion ?? ""
            ]
        )
    }

    private static let lastPrivacyControlSignatureKey = "com.rokt.sdk.lastPrivacyControlSignature"

    // The effective opt-outs, so an unset flag and an explicit `false` compare equal.
    private static func privacyControlSignature(_ privacyControl: RoktPrivacyControl?) -> String {
        [privacyControl?.noFunctional, privacyControl?.noTargeting, privacyControl?.doNotShareOrSell]
            .map { "\($0?.boolValue == true)" }
            .joined(separator: "|")
    }

    private static func diagnosticValue(_ flag: NSNumber?) -> String {
        flag.map { "\($0.boolValue)" } ?? "unset"
    }

    /// Merges `privacyControl` into the stored flags: a `nil` flag keeps its earlier value.
    func setPrivacyControl(_ privacyControl: RoktPrivacyControl) {
        logApiCallBuffered(
            Self.apiSetPrivacyControlCode,
            [
                "noFunctional": Self.diagnosticValue(privacyControl.noFunctional),
                "noTargeting": Self.diagnosticValue(privacyControl.noTargeting),
                "doNotShareOrSell": Self.diagnosticValue(privacyControl.doNotShareOrSell)
            ]
        )
        // A call that sets no flag changes nothing: not the flags, the stored signature or the cache.
        guard privacyControl.noFunctional != nil
            || privacyControl.noTargeting != nil
            || privacyControl.doNotShareOrSell != nil
        else { return }

        struct PrivacyUpdate {
            let didChange: Bool
            let didChangeInMemory: Bool
            let becameStricter: Bool
            let newSignature: String
        }
        // UserDefaults posts its change notification synchronously, so it is read and written outside
        // the lock: an observer that calls back into the SDK must not find the lock held.
        let storedSignature = UserDefaults.standard.string(forKey: Self.lastPrivacyControlSignatureKey)
        let update: PrivacyUpdate = privacyControlLock.withLock {
            let current = _privacyControl
            let merged = RoktPrivacyControl(
                noFunctionalNumber: privacyControl.noFunctional ?? current?.noFunctional,
                noTargetingNumber: privacyControl.noTargeting ?? current?.noTargeting,
                doNotShareOrSellNumber: privacyControl.doNotShareOrSell ?? current?.doNotShareOrSell
            )
            let newSignature = Self.privacyControlSignature(merged)
            let inMemoryChanged = Self.privacyControlSignature(current) != newSignature
            let becameStricter = Self.isPrivacyControlStricter(previous: current, current: merged)
            let previousSignature: String? = if let current {
                Self.privacyControlSignature(current)
            } else if let storedSignature {
                storedSignature
            } else if hasExecutedInSession {
                Self.privacyControlSignature(nil)
            } else {
                nil
            }
            _privacyControl = merged
            let changed = if let previousSignature {
                previousSignature != newSignature
            } else {
                false
            }
            if changed {
                mustBypassCacheOnNextExecute = true
                pendingCacheClearCount += 1
            }
            if becameStricter {
                _privacyGeneration &+= 1
            }
            return PrivacyUpdate(
                didChange: changed,
                didChangeInMemory: inMemoryChanged,
                becameStricter: becameStricter,
                newSignature: newSignature
            )
        }
        // shortcut: two concurrent calls can persist the older signature, so the next launch clears the
        // cache once too often or too few; cache keys carry the effective flags, so no stale experience
        // is served. Order the writes on a serial queue if that ever matters.
        if storedSignature != update.newSignature {
            UserDefaults.standard.set(update.newSignature, forKey: Self.lastPrivacyControlSignatureKey)
        }
        if update.didChange {
            ExperienceCacheManager.clearCache(
                success: { [weak self] in
                    self?.finishPendingCacheClear(succeeded: true)
                },
                failure: { [weak self] in
                    self?.finishPendingCacheClear(succeeded: false)
                }
            )
        }
        if update.becameStricter {
            notifyPlacementPageStoreInvalidation()
        } else if update.didChangeInMemory {
            notifyPlacementPageStorePrivacyRelaxation()
        }
    }

    internal static func isPrivacyControlStricter(
        previous: RoktPrivacyControl?,
        current: RoktPrivacyControl?
    ) -> Bool {
        let prevNoFunctional = previous?.noFunctional?.boolValue == true
        let prevNoTargeting = previous?.noTargeting?.boolValue == true
        let prevDoNotShareOrSell = previous?.doNotShareOrSell?.boolValue == true
        let currNoFunctional = current?.noFunctional?.boolValue == true
        let currNoTargeting = current?.noTargeting?.boolValue == true
        let currDoNotShareOrSell = current?.doNotShareOrSell?.boolValue == true
        return (currNoFunctional && !prevNoFunctional)
            || (currNoTargeting && !prevNoTargeting)
            || (currDoNotShareOrSell && !prevDoNotShareOrSell)
    }

    internal func isPrivacyControlStricter(than other: RoktPrivacyControl?) -> Bool {
        privacyControlLock.withLock {
            Self.isPrivacyControlStricter(previous: other, current: _privacyControl)
        }
    }

    internal func privacyControlMatches(_ other: RoktPrivacyControl?) -> Bool {
        privacyControlLock.withLock {
            Self.privacyControlSignature(_privacyControl) == Self.privacyControlSignature(other)
        }
    }

    internal func clearExperienceCache() {
        privacyControlLock.withLock {
            mustBypassCacheOnNextExecute = true
            pendingCacheClearCount += 1
        }
        ExperienceCacheManager.clearCache(
            success: { [weak self] in
                self?.finishPendingCacheClear(succeeded: true)
            },
            failure: { [weak self] in
                self?.finishPendingCacheClear(succeeded: false)
            }
        )
    }

    private func finishPendingCacheClear(succeeded: Bool) {
        privacyControlLock.withLock {
            if pendingCacheClearCount > 0 {
                pendingCacheClearCount -= 1
            }
            if succeeded {
                if pendingCacheClearCount == 0 {
                    cacheClearFailed = false
                }
            } else {
                cacheClearFailed = true
            }
        }
    }

    internal func latchPrivacyAndCacheBypassForStore() -> (RoktPrivacyControl?, Bool) {
        let initialized = isInitialized && roktTagId != nil
        return privacyControlLock.withLock { () -> (RoktPrivacyControl?, Bool) in
            let current = _privacyControl
            let bypass = mustBypassCacheOnNextExecute || pendingCacheClearCount > 0 || cacheClearFailed
            if initialized {
                mustBypassCacheOnNextExecute = false
                hasExecutedInSession = true
            }
            return (current, bypass)
        }
    }

    private func notifyPlacementPageStorePrivacyRelaxation() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                _placementPageStore?.reopenNoOffersEntriesForPrivacyRelaxation()
            }
        } else {
            Task { @MainActor [weak self] in
                self?._placementPageStore?.reopenNoOffersEntriesForPrivacyRelaxation()
            }
        }
    }

    private func notifyPlacementPageStoreInvalidation() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                _placementPageStore?.invalidateAllForSessionOrPrivacyChange()
            }
        } else {
            Task { @MainActor [weak self] in
                self?._placementPageStore?.invalidateAllForSessionOrPrivacyChange()
            }
        }
    }

    private func notifyPlacementPageStoreReinitialization() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                _placementPageStore?.invalidateActiveEntriesForReinitialization()
            }
        } else {
            Task { @MainActor [weak self] in
                self?._placementPageStore?.invalidateActiveEntriesForReinitialization()
            }
        }
    }

    internal func effectiveCacheAttributes(
        for attributes: [String: String],
        privacyControl: RoktPrivacyControl?,
        config: RoktConfig? = nil
    ) -> [String: String] {
        // An empty cacheAttributes map would give every call the same key, so it counts as unset.
        let effectiveConfig = config ?? roktConfig
        let configuredCacheAttributes = effectiveConfig.cacheConfig.cacheAttributes ?? [:]
        var cacheAttributes = configuredCacheAttributes.isEmpty ? attributes : configuredCacheAttributes
        // Purchase attributes in the key come only from the call: a response cached for one payment
        // type or order must never be served to a call carrying another, nor to a call carrying none.
        // A purchase value written into a fixed key would make a call that does not send it look like
        // one that does, so those are dropped first.
        cacheAttributes = cacheAttributes.filter { !ExperienceCacheUtils.isPerCallPurchaseAttributeKey($0.key) }
        for (key, value) in attributes where ExperienceCacheUtils.isPerCallPurchaseAttributeKey(key) {
            cacheAttributes[key] = value
        }
        let privacyPayload = RoktAPIHelper.getPrivacyControlPayload(
            attributes: attributes,
            privacyControl: privacyControl
        )
        for (key, isEnabled) in privacyPayload where isEnabled {
            cacheAttributes[key] = "true"
        }
        return cacheAttributes
    }

    // MARK: - Public API usage diagnostics

    /// Bounded, non-PII format guard for the mParticle public-API diagnostic codes forwarded by
    /// the Rokt kit. Accepts uppercase SNAKE_CASE identifiers only (e.g. `LOG_EVENT`), 1...40
    /// chars — which structurally excludes event/screen names, attribute values, URLs, and ids
    /// from ever reaching the `code` tag. Malformed codes are dropped by the caller.
    static func isValidMParticleApiCode(_ code: String) -> Bool {
        guard (1...40).contains(code.count), let first = code.first, ("A"..."Z").contains(first) else {
            return false
        }
        return code.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }

    /// Log a public API call, buffering it until init when the SDK isn't initialised yet. This supports
    /// `globalEvents`, mParticle API forwarding, and configuration APIs that may run before init.
    func logApiCallBuffered(_ code: String, _ additionalInfo: [String: String] = [:]) {
        let shouldSend = pendingApiLogsLock.withLock {
            guard roktTagId == nil else { return true }
            // Bounded buffer — a wrapper spamming setFrameworkType pre-init must not grow it unbounded.
            guard pendingApiLogs.count < Self.maxPendingApiLogs else { return false }
            pendingApiLogs.append((code, additionalInfo))
            return false
        }
        if shouldSend {
            RoktAPIHelper.logApiCalled(code, additionalInfo)
        }
    }

    func setRoktTagIdAndDrainPendingApiLogs(
        _ roktTagId: String
    ) -> [(code: String, info: [String: String])] {
        pendingApiLogsLock.withLock {
            self.roktTagId = roktTagId
            let logs = pendingApiLogs
            pendingApiLogs.removeAll()
            return logs
        }
    }

    // Shows the widget on top the visible view controller
    private func showNow(payload: ExecutePayload) {
        guard isInitialized else {
            pendingPayload = payload
            return
        }
        if let layoutPage = payload.layoutPage, #available(iOS 15, *) {
            showNow(layoutPage: layoutPage,
                    startDate: payload.startDate,
                    selectionId: payload.selectionId)
        } else {
            _swiftUiExecuteLayout = nil
            _swiftUiExecuteLayoutIsReplaceable = true
        }
        notifyExecuteIdleObservers()
    }

    private func showNow(layoutPage: LayoutPageExecutePayload,
                         startDate: Date,
                         selectionId: String) {
        pendingPayload = nil
        roktEvent?(RoktEvent.HideLoadingIndicator())

        if let swiftUiExecuteLayout,
           let presentationObserver = swiftUiExecuteLayout as? DeferredLayoutPresentationObserving {
            let layoutLoader = swiftUiExecuteLayout
            let uxConfig = roktConfig.getUXConfig()
            let eventCallback = roktEvent
            placements = nil
            _swiftUiExecuteLayout = nil
            _swiftUiExecuteLayoutIsReplaceable = true

            let presentDeferredLayout = { [weak self] in
                guard let self else { return }
                guard presentationObserver.canAcceptPresentation() else {
                    self.removeEventHandler(for: selectionId)
                    return
                }
                let uxHelper = RoktUX()
                self.initialStateBag(uxHelper: uxHelper, selectionId: selectionId, onRoktEvent: eventCallback)
                let syncFailureLock = NSLock()
                var syncLayoutFailureCount = 0
                uxHelper.loadLayout(
                    startDate: startDate,
                    pageModel: layoutPage.pageModel,
                    layoutPluginViewStates: layoutPage.cacheProperties?.pluginViewStates,
                    defaultLayoutLoader: layoutLoader,
                    config: uxConfig,
                    onEmbeddedSizeChange: { [weak self] selectedPlacementName, widgetHeight in
                        self?.callOnEmbeddedSizeChange(selectionId,
                                                       selectedPlacementName: selectedPlacementName,
                                                       widgetHeight: widgetHeight)
                    },
                    onRoktUXEvent: { [weak self] uxEvent in
                        if uxEvent is RoktUXEvent.LayoutFailure {
                            syncFailureLock.withLock {
                                syncLayoutFailureCount += 1
                            }
                        }
                        self?.callOnRoktUXEvent(selectionId, uxEvent: uxEvent)
                    },
                    onRoktPlatformEvent: { [weak self] payload in
                        self?.processedEvents?.process(payload,
                                                       executeId: selectionId,
                                                       cacheProperties: layoutPage.cacheProperties)
                    },
                    onPluginViewStateChange: { pluginViewState in
                        layoutPage.cacheProperties?.onPluginViewStateChange?(pluginViewState)
                    }
                )
                let failureCount = syncFailureLock.withLock { syncLayoutFailureCount }
                let layoutPluginCount = layoutPage.pageModel.layoutPlugins?.count ?? 0
                if layoutPluginCount > 0 && failureCount < layoutPluginCount {
                    presentationObserver.markPresentationStarted()
                }
            }
            if Thread.isMainThread {
                presentDeferredLayout()
            } else {
                DispatchQueue.main.async(execute: presentDeferredLayout)
            }
            return
        }

        let uxHelper = RoktUX()
        initialStateBag(uxHelper: uxHelper, selectionId: selectionId, onRoktEvent: roktEvent)

        if let swiftUiExecuteLayout {
            uxHelper.loadLayout(
                startDate: startDate,
                pageModel: layoutPage.pageModel,
                layoutPluginViewStates: layoutPage.cacheProperties?.pluginViewStates,
                defaultLayoutLoader: swiftUiExecuteLayout,
                config: roktConfig.getUXConfig(),
                onEmbeddedSizeChange: {[weak self] selectedPlacementName, widgetHeight in
                    self?.callOnEmbeddedSizeChange(selectionId,
                                                   selectedPlacementName: selectedPlacementName,
                                                   widgetHeight: widgetHeight)
                },
                onRoktUXEvent: { [weak self] uxEvent in
                    self?.callOnRoktUXEvent(selectionId, uxEvent: uxEvent)
                },
                onRoktPlatformEvent: { [weak self] payload in
                    self?.processedEvents?.process(payload,
                                                   executeId: selectionId,
                                                   cacheProperties: layoutPage.cacheProperties)
                }, onPluginViewStateChange: { pluginViewState in
                    layoutPage.cacheProperties?.onPluginViewStateChange?(pluginViewState)
                }
            )
        } else {
            uxHelper.loadLayout(
                startDate: startDate,
                pageModel: layoutPage.pageModel,
                layoutPluginViewStates: layoutPage.cacheProperties?.pluginViewStates,
                layoutLoaders: placements,
                config: roktConfig.getUXConfig(),
                onEmbeddedSizeChange: {[weak self] selectedPlacementName, widgetHeight in
                    self?.callOnEmbeddedSizeChange(selectionId,
                                                   selectedPlacementName: selectedPlacementName,
                                                   widgetHeight: widgetHeight)
                },
                onRoktUXEvent: { [weak self] uxEvent in
                    self?.callOnRoktUXEvent(selectionId, uxEvent: uxEvent)
                },
                onRoktPlatformEvent: { [weak self] payload in
                    self?.processedEvents?.process(payload,
                                                   executeId: selectionId,
                                                   cacheProperties: layoutPage.cacheProperties)
                }, onPluginViewStateChange: { pluginViewState in
                    layoutPage.cacheProperties?.onPluginViewStateChange?(pluginViewState)
                }
            )
        }

        placements = nil
        _swiftUiExecuteLayout = nil
        _swiftUiExecuteLayoutIsReplaceable = true
    }

    // Determines and schedules the appropriate time to show the widget
    private func show(_ payload: ExecutePayload) {
        showNow(payload: payload)
    }

    private func setSharedItems(attributes: [String: String],
                                onRoktEvent: ((RoktEvent) -> Void)?,
                                config: RoktConfig?) {
        self.roktEvent = onRoktEvent
        self.attributes = attributes
        processedEvents = PlatformEventProcessor(stateBagManager: stateManager, roktImplementation: self)
        fontDiagnostics = FontDiagnosticsViewModel()
        // A call without a config must not inherit the previous call's cache config: that would read
        // and write the cache for a call that never asked for it. The color mode carries over as before.
        roktConfig = config ?? RoktConfig.Builder().colorMode(roktConfig.colorMode).build()
    }

    private func isPrivacyDenied(_ status: ATTrackingManager.AuthorizationStatus) -> Bool {
        return status == .denied || status == .restricted
    }

    private func sendDiagnostics(
        _ message: String,
        error: Error,
        statusCode: Int?,
        response: String,
        additionalInfo: [String: Any] = [:]
    ) {
        let callStack = "response: \(response) ,statusCode: \(String(describing: statusCode))" +
            " ,error: \(error.localizedDescription)"
        diagnosticsSender(message, callStack, additionalInfo)
        RoktLogger.shared.verbose(callStack)
    }

    private func initialStateBag(uxHelper: AnyObject? = nil,
                                 selectionId: String? = nil,
                                 onRoktEvent: ((RoktEvent) -> Void)?) {
        let executeId = selectionId ?? UUID().uuidString
        stateManager.addState(
            id: executeId,
            state: ExecuteStateBag(
                uxHelper: uxHelper,
                onRoktEvent: onRoktEvent
            )
        )
    }

    private func callOnLoad(_ executeId: String) {
        guard let stateBag = stateManager.getState(id: executeId) else { return }
        stateManager.increasePlacements(id: executeId)
    }
    private func callOnUnLoad(_ executeId: String) {
        guard let stateBag = stateManager.getState(id: executeId) else {
            // The execution state was already discarded, so nothing further can be delivered for
            // this execute and the handler would otherwise be retained indefinitely.
            scheduleEventHandlerRemoval(for: executeId)
            return
        }
        stateManager.decreasePlacements(id: executeId)
        if stateBag.loadedPlacements <= 0 {
            if !isStoreExecuteOrDraining(executeId) {
                clearCallBacks()
            }
            scheduleEventHandlerRemoval(for: executeId)
        }
    }

    func setEventHandler(_ handler: @escaping (RoktEvent) -> Void, for executeId: String) {
        eventHandlersLock.lock()
        defer { eventHandlersLock.unlock() }
        eventHandlers[executeId] = handler
    }

    func eventHandler(for executeId: String) -> ((RoktEvent) -> Void)? {
        eventHandlersLock.lock()
        defer { eventHandlersLock.unlock() }
        return eventHandlers[executeId]
    }

    internal func removeEventHandler(for executeId: String) {
        eventHandlersLock.lock()
        defer { eventHandlersLock.unlock() }
        eventHandlers.removeValue(forKey: executeId)
    }

    /// Resetting the execution state has to drop what is still pending from a previous layout —
    /// a retained handler, a debounced height — or it outlives that layout and keeps calling back
    /// into a host that has moved on.
    private func clearRetainedExecutionCallbacks() {
        eventHandlersLock.lock()
        eventHandlers.removeAll()
        eventHandlersLock.unlock()

        cancelPendingSizeChanges()
        cancelPendingStoreExecuteCleanups()
    }

    private func invalidateDeferredSessionState() {
        executeIdleObserversLock.withLock {
            _sessionGeneration &+= 1
            executeIdleObservers.removeAll()
        }
        cancelPendingInitExecutes()
        notifyPlacementPageStoreInvalidation()
    }

    private func takePendingSizeChange(for key: SizeChangeKey) -> DispatchWorkItem? {
        sizeChangeWorkItemsLock.lock()
        defer { sizeChangeWorkItemsLock.unlock() }
        return sizeChangeWorkItems.removeValue(forKey: key)
    }

    private func setPendingSizeChange(_ workItem: DispatchWorkItem, for key: SizeChangeKey) {
        sizeChangeWorkItemsLock.lock()
        defer { sizeChangeWorkItemsLock.unlock() }
        sizeChangeWorkItems[key] = workItem
    }

    private func cancelPendingSizeChanges() {
        sizeChangeWorkItemsLock.lock()
        let pending = Array(sizeChangeWorkItems.values)
        sizeChangeWorkItems.removeAll()
        sizeChangeWorkItemsLock.unlock()
        pending.forEach { $0.cancel() }
    }

    /// Keys the removal on `executeId` so a second execute started while this placement was still
    /// on screen keeps its own handler.
    private func scheduleEventHandlerRemoval(for executeId: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + eventHandlerGraceInterval) { [weak self] in
            self?.removeEventHandler(for: executeId)
        }
    }

    /// A height of 0 is the collapse signal, so it bypasses the debounce: the execute has already
    /// unloaded by the time the close path reports it, and a delayed emit would be dropped.
    func callOnEmbeddedSizeChange(_ executeId: String,
                                  selectedPlacementName: String,
                                  widgetHeight: CGFloat) {
        let roundedHeight = ceil(widgetHeight)
        let event = RoktEvent.EmbeddedSizeChanged(
            identifier: selectedPlacementName,
            updatedHeight: roundedHeight
        )

        let key = SizeChangeKey(executeId: executeId, placementName: selectedPlacementName)
        takePendingSizeChange(for: key)?.cancel()

        guard roundedHeight > 0 else {
            callOnRoktEvent(executeId, event: event)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.takePendingSizeChange(for: key)
            self?.callOnRoktEvent(executeId, event: event)
        }
        setPendingSizeChange(workItem, for: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + sizeChangeDebounceInterval,
                                      execute: workItem)
    }

    func callOnRoktUXEvent(_ executeId: String,
                           uxEvent: RoktUXEvent) {
        if uxEvent is RoktUXEvent.FirstPositiveEngagement {
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
        } else if let event = uxEvent as? RoktUXEvent.OpenUrl {
            if event.type == .passthrough {
                callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
                event.onClose?(event.id)
            } else {
                linkHandler.linkHandler(urlString: event.url,
                                        type: event.type,
                                        completionHandler: {
                    event.onClose?(event.id)
                }, failureHandler: {
                    event.onError?(event.id, NSError(domain: Self.urlOpenErrorDomain,
                                                     code: Self.urlOpenErrorCode,
                                                     userInfo: [
                                                         NSLocalizedDescriptionKey: Self.urlOpenErrorDescription
                                                     ]))
                })
            }
        } else if (uxEvent as? RoktUXEvent.LayoutFailure) != nil {
            let wasStoreExecute = isStoreExecute(executeId)
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
            callOnUnLoad(executeId)
            if !wasStoreExecute {
                placements = nil
                _swiftUiExecuteLayout = nil
                _swiftUiExecuteLayoutIsReplaceable = true
            }
        } else if (uxEvent as? RoktUXEvent.LayoutInteractive) != nil {
            // Track placement load (count gates clearCallBacks).
            callOnLoad(executeId)
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
        } else if (uxEvent as? RoktUXEvent.LayoutClosed) != nil
                    || (uxEvent as? RoktUXEvent.LayoutCompleted) != nil {
            // Track placement unload.
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
            callOnUnLoad(executeId)
        } else if let event = uxEvent as? RoktUXEvent.CartItemInstantPurchase {
            storeExecuteStateLock.withLock {
                pendingPurchaseContextByExecuteId[executeId] = (
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId
                )
            }
            callOnRoktEvent(executeId, event: RoktEvent.CartItemInstantPurchaseInitiated(
                identifier: event.layoutId,
                catalogItemId: event.catalogItemId,
                cartItemId: event.cartItemId
            ))
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
        } else if let event = uxEvent as? RoktUXEvent.CartItemDevicePay {
            let wasStoreExecute = isStoreExecute(executeId)
            let storeFallbackAttributes = storeAttributes(for: executeId)
            // Forward the public initiation and device-pay events to the partner
            callOnRoktEvent(executeId, event: RoktEvent.CartItemInstantPurchaseInitiated(
                identifier: event.layoutId,
                catalogItemId: event.catalogItemId,
                cartItemId: event.cartItemId
            ))
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
            if wasStoreExecute && !isStoreExecute(executeId) {
                return
            }

            // Map PaymentProvider -> PaymentMethodType. Switching on the enum (not its
            // rawValue) makes a future schema rename a compile-time error rather than a
            // silent .default; @unknown default covers cases added in newer DcuiSchema versions.
            let paymentMethod: PaymentMethodType
            // PascalCase wire token for the cart `initialize-purchase` body's `paymentProvider`
            // field — pass-through of the upstream DcuiSchema `PaymentProvider` enum so backend
            // can disambiguate routing (e.g. Stripe-routed ApplePay vs built-in ApplePay).
            // Matches the web SDK payload on `INITIATE_DEVICE_PAY_EVENT`.
            let paymentProviderWireValue: String
            // Card schema and Stripe schema both map to PaymentMethodType.card today;
            // routes diverge in processPayment via builtInCardDevicePaySession (set only for `.card`).
            let isBuiltInCardForwarding = (event.paymentProvider == .card)
            switch event.paymentProvider {
            case .applePay:
                paymentMethod = .applePay
                paymentProviderWireValue = "ApplePay"
            case .stripe:
                paymentMethod = .card
                paymentProviderWireValue = "Stripe"
            case .afterpay:
                paymentMethod = .afterpay
                paymentProviderWireValue = "Afterpay"
            case .paypal:
                paymentMethod = .paypal
                paymentProviderWireValue = "PayPal"
            case .card:
                paymentMethod = .card
                paymentProviderWireValue = "Card"
            case .googlePay:
                RoktLogger.shared.error("GooglePay device-pay not supported on iOS")
                devicePayFinalized(executeId: executeId, layoutId: event.layoutId,
                                   catalogItemId: event.catalogItemId, success: false)
                return
            @unknown default:
                RoktLogger.shared.error("Unsupported payment provider: \(event.paymentProvider.rawValue)")
                devicePayFinalized(executeId: executeId, layoutId: event.layoutId,
                                   catalogItemId: event.catalogItemId, success: false)
                return
            }

            // Build PaymentItem from event data
            let amount = event.totalPrice ?? event.unitPrice ?? 0
            let item = PaymentItem(
                id: event.catalogItemId,
                name: event.name,
                amount: amount,
                currency: event.currency
            )

            // Build PaymentContext from backend-provided TransactionData, falling
            // back to partner-supplied attributes if the offer did not include
            // transaction data (e.g. older backend versions).
            let context: PaymentContext
            switch paymentMethod {
            case .afterpay, .paypal:
                let fallbackAttributes = storeFallbackAttributes
                let billing = buildContactAddress(
                    from: event.transactionData?.billingAddress,
                    attributes: fallbackAttributes
                ) ?? buildContactAddressFromAttributes(attributes: fallbackAttributes)
                let shipping = buildContactAddress(
                    from: event.transactionData?.shippingAddress,
                    attributes: fallbackAttributes
                ) ?? buildContactAddressFromAttributes(attributes: fallbackAttributes)
                let returnURL: String?
                let cancelURL: String?
                if paymentMethod == .paypal {
                    guard let scheme = builtInPayPalRedirectURLScheme else {
                        RoktLogger.shared.error(Self.builtInPayPalMissingRedirectSchemeMessage)
                        devicePayFinalized(executeId: executeId, layoutId: event.layoutId,
                                           catalogItemId: event.catalogItemId, success: false)
                        return
                    }
                    let urls = BuiltInPayPalRedirectURLs.returnAndCancelURLs(forBareScheme: scheme)
                    returnURL = urls.returnURL
                    cancelURL = urls.cancelURL
                } else {
                    returnURL = nil
                    cancelURL = nil
                }
                context = PaymentContext(
                    billingAddress: billing,
                    shippingAddress: shipping,
                    returnURL: returnURL,
                    cancelURL: cancelURL
                )
            case .card where isBuiltInCardForwarding:
                // Built-in card forwarding needs shipping/billing for /v1/cart/purchase but
                // no hosted-approval return/cancel URLs (Step-2 is a direct API call).
                let fallbackAttributes = storeFallbackAttributes
                let billing = buildContactAddress(
                    from: event.transactionData?.billingAddress,
                    attributes: fallbackAttributes
                ) ?? buildContactAddressFromAttributes(attributes: fallbackAttributes)
                let shipping = buildContactAddress(
                    from: event.transactionData?.shippingAddress,
                    attributes: fallbackAttributes
                ) ?? buildContactAddressFromAttributes(attributes: fallbackAttributes)
                context = PaymentContext(
                    billingAddress: billing,
                    shippingAddress: shipping,
                    returnURL: nil,
                    cancelURL: nil
                )
            default:
                context = PaymentContext()
            }

            // Find the topmost view controller for presenting the payment sheet
            guard let viewController = UIApplication.topViewController() else {
                RoktLogger.shared.error("No view controller available to present payment sheet")
                devicePayFinalized(executeId: executeId, layoutId: event.layoutId,
                                   catalogItemId: event.catalogItemId, success: false)
                return
            }

            let twoStepSessionFactory: (() -> BuiltInTwoStepDevicePaySession) = {
                BuiltInTwoStepDevicePaySession(
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId,
                    showConfirmation: { [weak self] layoutId, catalogItemId, catalogRuntimeData in
                        guard let self,
                              let state = self.stateManager.getState(id: executeId),
                              let ux = state.uxHelper as? RoktUX else { return }
                        ux.devicePayShowConfirmation(
                            layoutId: layoutId,
                            catalogItemId: catalogItemId,
                            catalogRuntimeData: catalogRuntimeData
                        )
                    }
                )
            }
            let paypalSession: BuiltInTwoStepDevicePaySession? = paymentMethod == .paypal
                ? twoStepSessionFactory()
                : nil
            let cardSession: BuiltInTwoStepDevicePaySession? = isBuiltInCardForwarding
                ? twoStepSessionFactory()
                : nil

            // Process the payment via the registered extension or built-in two-step flow
            paymentOrchestrator.processPayment(
                method: paymentMethod,
                paymentProvider: paymentProviderWireValue,
                item: item,
                context: context,
                cartItemId: event.cartItemId,
                from: viewController,
                builtInPayPalDevicePaySession: paypalSession,
                builtInCardDevicePaySession: cardSession
            ) { [weak self] result in
                self?.handleDevicePayPaymentCompletion(executeId: executeId, event: event, result: result)
            }
        } else if let event = uxEvent as? RoktUXEvent.CartItemForwardPayment {
            handleForwardPayment(executeId: executeId, event: event)
        } else {
            callOnRoktEvent(executeId, event: uxEvent.mapToRoktEvent)
        }
    }

    /// Resolve the unit and total price for a forward-payment event.
    ///
    /// - If both are present, use them as-is.
    /// - If only `unitPrice` is present, derive `totalPrice = unitPrice * quantity`.
    /// - If only `totalPrice` is present, derive `unitPrice = totalPrice / quantity`
    ///   (requires `quantity > 0`).
    /// - Returns `nil` if neither is present, or if only `totalPrice` is present
    ///   with a non-positive `quantity`.
    static func resolveForwardPaymentPrices(
        unitPrice: Decimal?,
        totalPrice: Decimal?,
        quantity: Decimal
    ) -> (unitPrice: Decimal, totalPrice: Decimal)? {
        switch (unitPrice, totalPrice) {
        case let (unit?, total?):
            return (unit, total)
        case let (unit?, nil):
            return (unit, unit * quantity)
        case let (nil, total?) where quantity > 0:
            return (total/quantity, total)
        default:
            return nil
        }
    }

    static func buildForwardPaymentRequest(
        from event: RoktUXEvent.CartItemForwardPayment,
        fulfillmentDetails: FulfillmentDetails? = nil
    ) -> PurchaseRequest? {
        guard let prices = resolveForwardPaymentPrices(
            unitPrice: event.unitPrice,
            totalPrice: event.totalPrice,
            quantity: event.quantity
        ) else {
            return nil
        }

        let item = UpsellItem(
            cartItemId: event.cartItemId,
            catalogItemId: event.catalogItemId,
            quantity: event.quantity,
            unitPrice: prices.unitPrice,
            totalPrice: prices.totalPrice,
            currency: event.currency
        )

        return PurchaseRequest(
            totalUpsellPrice: prices.totalPrice,
            currency: event.currency,
            upsellItems: [item],
            paymentDetails: PurchasePaymentDetails(
                token: nil,
                partnerPaymentReference: event.transactionData?.partnerPaymentReference
            ),
            fulfillmentDetails: fulfillmentDetails
        )
    }

    static func resolveForwardPaymentFinalization(
        from response: PurchaseResponse
    ) -> (success: Bool, failureReason: String?) {
        if response.success {
            return (true, nil)
        }

        return (false, response.reason ?? unknownForwardPaymentFailureReason)
    }

    static func resolveForwardPaymentFinalization(
        fromFailureMessage message: String
    ) -> (success: Bool, failureReason: String?) {
        let failureReason = message.isEmpty ? unknownForwardPaymentFailureReason : message
        return (false, failureReason)
    }

    func handleDevicePayPaymentCompletion(executeId: String,
                                          event: RoktUXEvent.CartItemDevicePay,
                                          result: PaymentSheetResult) {
        switch result.outcome {
        case .succeeded:
            callOnRoktEvent(executeId, event: RoktEvent.CartItemInstantPurchase(
                identifier: event.layoutId,
                name: event.name,
                cartItemId: event.cartItemId,
                catalogItemId: event.catalogItemId,
                currency: event.currency,
                description: event.description,
                linkedProductId: event.linkedProductId,
                providerData: event.providerData,
                quantity: NSDecimalNumber(decimal: event.quantity),
                totalPrice: event.totalPrice.map { NSDecimalNumber(decimal: $0) },
                unitPrice: event.unitPrice.map { NSDecimalNumber(decimal: $0) }
            ))
            devicePayFinalized(
                executeId: executeId,
                layoutId: event.layoutId,
                catalogItemId: event.catalogItemId,
                success: true
            )
        case .canceled:
            devicePayRetry(
                executeId: executeId,
                layoutId: event.layoutId,
                catalogItemId: event.catalogItemId
            )
        case .failed:
            callOnRoktEvent(executeId, event: RoktEvent.CartItemInstantPurchaseFailure(
                identifier: event.layoutId,
                catalogItemId: event.catalogItemId,
                cartItemId: event.cartItemId,
                error: result.errorMessage
            ))
            devicePayFinalized(
                executeId: executeId,
                layoutId: event.layoutId,
                catalogItemId: event.catalogItemId,
                success: false
            )
        @unknown default:
            callOnRoktEvent(executeId, event: RoktEvent.CartItemInstantPurchaseFailure(
                identifier: event.layoutId,
                catalogItemId: event.catalogItemId,
                cartItemId: event.cartItemId,
                error: result.errorMessage
            ))
            devicePayFinalized(
                executeId: executeId,
                layoutId: event.layoutId,
                catalogItemId: event.catalogItemId,
                success: false
            )
        }
    }

    func handleForwardPayment(executeId: String,
                              event: RoktUXEvent.CartItemForwardPayment) {
        let presentedPayPal = paymentOrchestrator.presentPendingBuiltInPayPalForForwardPayment { [weak self] result in
            guard let self else { return }
            switch result.outcome {
            case .succeeded:
                self.forwardPaymentFinalized(
                    executeId: executeId,
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId,
                    success: true,
                    failureReason: nil
                )
            case .canceled:
                self.forwardPaymentFinalized(
                    executeId: executeId,
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId,
                    success: false,
                    failureReason: "User cancelled PayPal checkout"
                )
            case .failed:
                self.forwardPaymentFinalized(
                    executeId: executeId,
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId,
                    success: false,
                    failureReason: result.errorMessage ?? Self.unknownForwardPaymentFailureReason
                )
            @unknown default:
                self.forwardPaymentFinalized(
                    executeId: executeId,
                    layoutId: event.layoutId,
                    catalogItemId: event.catalogItemId,
                    success: false,
                    failureReason: Self.unknownForwardPaymentFailureReason
                )
            }
        }
        if presentedPayPal {
            return
        }

        let forwardPaymentCartPurchase = ForwardPaymentCartPurchaseCoordinator(
            paymentOrchestrator: paymentOrchestrator,
            unknownFailureReason: Self.unknownForwardPaymentFailureReason,
            missingPriceFailureReason: Self.missingForwardPaymentPriceReason,
            resolveCartPurchaseFinalization: { RoktInternalImplementation.resolveForwardPaymentFinalization(from: $0) },
            resolveTransportFailureFinalization: {
            RoktInternalImplementation.resolveForwardPaymentFinalization(fromFailureMessage: $0) },
            emitRoktEvent: { [weak self] executeId, event in
                self?.callOnRoktEvent(executeId, event: event)
            },
            finalizeForwardPayment: { [weak self] executeId, layoutId, catalogItemId, success, failureReason in
                self?.forwardPaymentFinalized(
                    executeId: executeId,
                    layoutId: layoutId,
                    catalogItemId: catalogItemId,
                    success: success,
                    failureReason: failureReason
                )
            }
        )
        forwardPaymentCartPurchase.performForwardPaymentCartPurchase(
            executeId: executeId,
            event: event
        )
    }

    private func callOnRoktEvent(_ executeId: String,
                                 event: RoktEvent?) {
        guard let event else { return }
        if let handler = eventHandler(for: executeId) {
            handler(event)
        } else {
            stateManager.getState(id: executeId)?.onRoktEvent?(event)
        }
    }

    private func conclude(withFailure: Bool = false, executeId: String? = nil) {
        let failureHandler = roktEvent
        clearCallBacks()
        _swiftUiExecuteLayout = nil
        _swiftUiExecuteLayoutIsReplaceable = true
        if let executeId {
            removeEventHandler(for: executeId)
        }

        failureHandler?(RoktEvent.HideLoadingIndicator())

        if withFailure {
            failureHandler?(RoktEvent.PlacementFailure(identifier: nil))
        }

        notifyExecuteIdleObservers()
    }

    private func notifyExecuteIdleObservers() {
        let hasObservers = executeIdleObserversLock.withLock { !executeIdleObservers.isEmpty }
        guard hasObservers else { return }
        DispatchQueue.main.async { [weak self] in
            self?.drainNextExecuteIdleObserver()
        }
    }

    private func drainNextExecuteIdleObserver() {
        while true {
            let next: ExecuteIdleObserver? =
                executeIdleObserversLock.withLock {
                    guard !isExecuting, !executeIdleObservers.isEmpty else { return nil }
                    return executeIdleObservers.removeFirst()
                }
            guard let next else { return }
            guard next.tagId == roktTagId, next.sessionGeneration == sessionGeneration else { continue }
            next.handler()
        }
    }

    func clearCallBacks() {
        placements = nil
        roktEvent = nil
    }

    private func sentEventToListeners(viewName: String?, roktEvent: RoktEvent) {
        if let viewName, let eventListener = roktEventMap[viewName] {
            eventListener?(roktEvent)
        }
    }

    internal func deliverEventToViewListeners(viewName: String?, roktEvent: RoktEvent) {
        sentEventToListeners(viewName: viewName, roktEvent: roktEvent)
    }

    private func addGlobalEventListener(_ onEvent: @escaping (RoktEvent) -> Void) {
        globalEventListenersLock.lock()
        defer { globalEventListenersLock.unlock() }
        globalEventListeners.append(onEvent)
    }

    func removeAllGlobalEventListeners() {
        globalEventListenersLock.lock()
        defer { globalEventListenersLock.unlock() }
        globalEventListeners.removeAll()
    }

    private func sendEventToGlobalListeners(_ roktEvent: RoktEvent) {
        globalEventListenersLock.lock()
        let listeners = globalEventListeners
        globalEventListenersLock.unlock()
        listeners.forEach { $0(roktEvent) }
    }

    func initWith(
        roktTagId: String,
        mParticleKitDetails: MParticleKitDetails?
    ) {
        RoktLogger.shared.info("initWithCallback called with tagId: \(roktTagId.prefix(8))..., " +
                               "mParticleKitDetails: \(mParticleKitDetails != nil ? "present" : "nil")")

        let initStartTime = RoktSDKDateHandler.currentDate()

        if let mParticleKitDetails {
            RoktLogger.shared.debug("Updating mParticle kit details")
            NetworkingHelper.updateMParticleKitDetails(mParticleKitDetails: mParticleKitDetails)
        }

        // Nothing to restart: the in-flight init, or its scheduled retry, reports through the same global events.
        // Starting another would only add requests to a connection that is struggling.
        let startedAttempt: InitAttempt
        switch claimInit(tagId: roktTagId, startTime: initStartTime) {
        case .join:
            RoktLogger.shared.debug("Init already in progress for this tag id; joining it")
            return
        case .runWaitingRetry(let attempt, let startTime):
            RoktLogger.shared.debug("Init retry was waiting; running it now")
            performInit(roktTagId: roktTagId, initStartTime: startTime, attempt: attempt)
            return
        case .start(let attempt):
            startedAttempt = attempt
        }

        // Switching accounts. Runs before the new tag id is set, so buffered events are flushed
        // under the account that produced them; its undelivered batches are dropped rather than
        // replayed under the new one, and placements wait for the new account's init.
        if let previousTagId = sessionManager.storedTagId, previousTagId != roktTagId {
            // The previous account's init is already stale: claiming this one gave it a newer generation.
            isInitialized = false
            endSession()
            _ = txnPendingEventStore.drainValid()
        }

        let pendingApiLogs = setRoktTagIdAndDrainPendingApiLogs(roktTagId)
        sessionManager.storedTagId = roktTagId
        RoktAPIHelper.logApiCalled(mParticleKitDetails != nil ? Self.apiInitMParticleCode : Self.apiInitCode)
        pendingApiLogs.forEach { RoktAPIHelper.logApiCalled($0.code, $0.info) }
        isInitFailedForFont = false
        FontManager.resetFontRecoveryState()
        FontManager.resetDiskPressureState()
        notifyPlacementPageStoreReinitialization()
        stateManager = StateBagManager()
        clearRetainedExecutionCallbacks()

        // Resolves device-local attributes (e.g. Apple Pay capability) that must not be
        // computed inline on selectPlacements' caller. Independent of API init succeeding.
        AttributeEnrichment.shared.warmUp()

        RoktLogger.shared.debug("Starting API initialization request")
        performInit(roktTagId: roktTagId, initStartTime: initStartTime, attempt: startedAttempt)
    }

    private func performInit(roktTagId: String, initStartTime: Date, attempt: InitAttempt) {
        // A newer init may have claimed the episode since this attempt was given its generation.
        guard isCurrentInitGeneration(attempt.generation) else { return }
        let generation = attempt.generation
        let timeout = Self.initRequestTimeout(forAttempt: attempt.number)
        let service = makeTxnInitServiceOverride?(roktTagId, timeout)
            ?? defaultTxnInitService(roktTagId: roktTagId, requestTimeout: timeout)
        Task {
            do {
                let result = try await service.initSession()
                let initResponse = result.response.toInitRespose(featureFlags: result.featureFlags)
                DispatchQueue.main.async {
                    guard self.isCurrentInitGeneration(generation) else { return }
                    self.handleInitSuccess(initResponse, initStartTime: initStartTime, generation: generation)
                }
            } catch {
                let statusCode = Self.statusCode(from: error)
                DispatchQueue.main.async {
                    guard self.isCurrentInitGeneration(generation) else { return }
                    self.handleInitFailure(
                        error: error,
                        statusCode: statusCode,
                        response: "",
                        initStartTime: initStartTime,
                        generation: generation
                    )
                }
            }
        }
    }

    // Init completes on config; fonts load off the critical path (never block/fail init).
    private func handleInitSuccess(_ initResponse: InitRespose, initStartTime: Date, generation: Int) {
        RoktLogger.shared.info("API initialization succeeded")
        self.isInitialized = true
        endInitEpisode(generation: generation)
        self.initFeatureFlags = initResponse.featureFlags

        self.processedTimingsRequests = TimingsRequestProcessor()
        self.processedTimingsRequests?.setInitStartTime(initStartTime)

        self.clientTimeoutMilliseconds = initResponse.timeout != 0 ?
        initResponse.timeout : self.clientTimeoutMilliseconds
        self.defaultLaunchDelayMilliseconds = initResponse.delay != 0 ?
        initResponse.delay : self.defaultLaunchDelayMilliseconds
        NetworkingHelper.updateTimeout(timeout: self.clientTimeoutMilliseconds/1000)
        self.processedTimingsRequests?.setInitEndTime()

        RoktLogger.shared.info("Initialization complete - success: \(self.isInitialized)")
        self.sendEventToGlobalListeners(RoktEvent.InitComplete(success: self.isInitialized))

        // Replay any execute that arrived before init finished so it cannot touch a queued call's state.
        if let page = pendingPayload {
            showNow(payload: page)
        }

        // Replay any execute calls that arrived while init was in flight.
        replayPendingInitExecutes(forTagId: roktTagId, initGeneration: generation)

        // Replay event batches that failed to send in a previous session.
        replayPendingTxnEvents()

        let initFonts = initResponse.fonts
        FontManager.removeUnusedFonts(fonts: initFonts)
        RoktAPIHelper.downloadFonts(initFonts) {
            RoktLogger.shared.debug("Font download complete")
        }
    }

    private func handleInitFailure(
        error: Error,
        statusCode: Int?,
        response: String,
        initStartTime: Date,
        generation: Int
    ) {
        guard isCurrentInitGeneration(generation) else { return }
        RoktLogger.shared.error("Initialization failed - statusCode: \(statusCode ?? -1), " +
                                "error: \(error.localizedDescription)")
        self.isInitialized = false
        self.processedTimingsRequests?.setInitEndTime()
        NetworkingHelper.updateTimeout(timeout: self.clientTimeoutMilliseconds/1000)
        // Decided before the event goes out, so a listener that calls `initWith` in response finds the init over (or
        // waiting to retry) rather than still running.
        let retryScheduled = scheduleInitRetry(
            error: error,
            statusCode: statusCode,
            initStartTime: initStartTime,
            generation: generation
        )
        // Waiting calls get one PlacementFailure when the first init attempt fails, even if a retry is scheduled.
        failPendingInitExecutes(
            matchingInitGeneration: generation,
            reason: isInitFailedForFont ? Self.fontFailedError : Self.initFailedError
        )
        // While a retry is waiting, init has not failed yet: listeners hear nothing and nothing is reported, and a
        // later success reports `true` on its own. Only when init has given up is the failure announced and reported.
        guard !retryScheduled else { return }
        self.sendEventToGlobalListeners(RoktEvent.InitComplete(success: false))
        // A rate limit (429) is not a fault on this device and is not reported.
        if statusCode != Self.rateLimitedStatusCode {
            self.sendDiagnostics(
                Self.initDiagnosticCode,
                error: error,
                statusCode: statusCode,
                response: response
            )
        }
    }

    // Returns whether another attempt was scheduled.
    private func scheduleInitRetry(error: Error, statusCode: Int?, initStartTime: Date, generation: Int) -> Bool {
        guard let roktTagId, Self.isRetryable(error: error, statusCode: statusCode) else {
            // Nothing to retry, so a later `initWith` starts a fresh init.
            endInitEpisode(generation: generation)
            return false
        }
        // Nil when the retries are used up (which ends the episode) or a newer init has taken over.
        guard let waiting = recordWaitingRetry(generation: generation) else { return false }

        let delay = Self.initRetryDelay(forAttempt: waiting.retryIndex)
        RoktLogger.shared.info("Scheduling init retry \(waiting.retryIndex + 1) in \(delay)s")
        initRetryScheduler(delay) { [weak self] in
            guard let self, !self.isInitialized,
                  let attempt = self.claimWaitingRetryForTimer(token: waiting.token) else { return }
            self.performInit(roktTagId: roktTagId, initStartTime: initStartTime, attempt: attempt)
        }
        return true
    }

    // MARK: Init episode

    // Decides what a call to `initWith` does: start an init, join the one running, or run the retry that is waiting.
    // Starting an attempt gives it a new generation in the same step, so no other call can slip in between.
    private func claimInit(tagId: String, startTime: Date) -> InitClaim {
        initEpisodeLock.lock()
        defer { initEpisodeLock.unlock() }
        if let episode = activeInitEpisode, episode.tagId == tagId {
            guard !episode.requestInFlight,
                  episode.waitingRetryToken != nil,
                  let failedAt = episode.lastFailureAt,
                  RoktSDKDateHandler.currentDate().timeIntervalSince(failedAt) >= Self.minimumInitRetryGap else {
                return .join
            }
            lastInitGeneration += 1
            activeInitEpisode?.generation = lastInitGeneration
            activeInitEpisode?.requestInFlight = true
            activeInitEpisode?.waitingRetryToken = nil
            return .runWaitingRetry(
                InitAttempt(generation: lastInitGeneration, number: episode.retriesScheduled),
                startTime: episode.startTime
            )
        }
        lastInitGeneration += 1
        activeInitEpisode = InitEpisode(
            tagId: tagId,
            startTime: startTime,
            generation: lastInitGeneration,
            retriesScheduled: 0,
            requestInFlight: true,
            lastFailureAt: nil,
            waitingRetryToken: nil
        )
        return .start(InitAttempt(generation: lastInitGeneration, number: 0))
    }

    private func isCurrentInitGeneration(_ generation: Int) -> Bool {
        initEpisodeLock.lock()
        defer { initEpisodeLock.unlock() }
        return activeInitEpisode?.generation == generation
    }

    private func activeInitInFlight() -> (generation: Int, tagId: String)? {
        initEpisodeLock.lock()
        defer { initEpisodeLock.unlock() }
        guard let episode = activeInitEpisode, episode.requestInFlight else { return nil }
        return (generation: episode.generation, tagId: episode.tagId)
    }

    private func isInitRequestInFlight() -> Bool {
        activeInitInFlight() != nil
    }

    private func notInitializedDiagnosticReason(isBusy: Bool = false) -> String {
        if isBusy { return Self.executeInProgressError }
        if isInitFailedForFont { return Self.fontFailedError }
        if isInitRequestInFlight() { return Self.initInProgressError }
        return Self.initFailedError
    }

    private func emitPreExecuteFailure(
        viewName: String?,
        onRoktEvent: ((RoktEvent) -> Void)?,
        reason: String
    ) {
        let hideEvent = RoktEvent.HideLoadingIndicator()
        let failEvent = RoktEvent.PlacementFailure(identifier: nil)
        onRoktEvent?(hideEvent)
        sentEventToListeners(viewName: viewName, roktEvent: hideEvent)
        onRoktEvent?(failEvent)
        sentEventToListeners(viewName: viewName, roktEvent: failEvent)
        RoktAPIHelper.sendDiagnostics(
            message: Self.notInitializedDiagnosticCode,
            callStack: reason,
            severity: .info
        )
    }

    private func remainingInitWaitTimeout(placementOptions: RoktPlacementOptions?, now: Date? = nil) -> TimeInterval {
        let timeout = initWaitTimeoutSeconds
        guard let timestampMs = placementOptions?.jointSdkSelectPlacements, timestampMs > 0 else {
            return timeout
        }
        let callDate = Date(timeIntervalSince1970: Double(timestampMs)/1000.0)
        let current = now ?? currentDateProvider()
        let elapsed = max(0, current.timeIntervalSince(callDate))
        return max(0, timeout - elapsed)
    }

    private func captureTopViewController() -> UIViewController? {
        guard Thread.isMainThread else { return nil }
        return currentTopViewControllerProvider()
    }

    private func isCapturedPageStillActive(_ item: PendingInitExecute, checkCurrentViewController: Bool = true) -> Bool {
        guard item.hadCapturedPage else { return true }
        guard let captured = item.capturedTopViewController else { return false }
        guard checkCurrentViewController else { return true }
        guard let current = captureTopViewController() else { return false }
        return current === captured
    }

    private func enqueueIfInitInFlight(
        viewName: String?,
        attributes: [String: String],
        placements: [String: RoktEmbeddedView]?,
        config: RoktConfig?,
        placementOptions: RoktPlacementOptions?,
        expectedSessionGeneration: UInt64?,
        onRoktEvent: ((RoktEvent) -> Void)?,
        swiftUiLayout: LayoutLoader?,
        swiftUiLayoutIsReplaceable: Bool
    ) -> InitWaitEnqueueResult {
        guard let inFlight = activeInitInFlight() else {
            return isInitialized ? .initializedNow : .notWaiting
        }
        let initGeneration = inFlight.generation
        let now = currentDateProvider()
        let remainingTimeout = remainingInitWaitTimeout(placementOptions: placementOptions, now: now)
        guard remainingTimeout > 0 else {
            return .timedOut
        }
        let deadline = now.addingTimeInterval(remainingTimeout)
        let capturedVC = captureTopViewController()
        let id = UUID()
        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            self?.failPendingInitExecute(id: id, reason: Self.initTimeoutError)
        }
        let item = PendingInitExecute(
            id: id,
            tagId: inFlight.tagId,
            initGeneration: initGeneration,
            expectedSessionGeneration: expectedSessionGeneration,
            currentSessionGeneration: sessionGeneration,
            viewName: viewName,
            attributes: attributes,
            placements: placements,
            config: config,
            placementOptions: placementOptions,
            onRoktEvent: onRoktEvent,
            swiftUiLayout: swiftUiLayout,
            swiftUiLayoutIsReplaceable: swiftUiLayoutIsReplaceable,
            deadline: deadline,
            hadCapturedPage: capturedVC != nil,
            capturedTopViewController: capturedVC,
            timeoutWorkItem: timeoutWorkItem
        )
        var staleItemsToFail: [PendingInitExecute] = []
        let duplicateHeld: Bool = pendingInitExecutesLock.withLock {
            if !pendingInitExecutes.isEmpty {
                let onMain = Thread.isMainThread
                var active: [PendingInitExecute] = []
                for existing in pendingInitExecutes {
                    if isCapturedPageStillActive(existing, checkCurrentViewController: onMain) {
                        active.append(existing)
                    } else {
                        staleItemsToFail.append(existing)
                    }
                }
                if !active.isEmpty {
                    pendingInitExecutes = active
                    return true
                }
            }
            pendingInitExecutes = [item]
            return false
        }
        for stale in staleItemsToFail {
            stale.timeoutWorkItem.cancel()
            emitPreExecuteFailure(viewName: stale.viewName, onRoktEvent: stale.onRoktEvent, reason: Self.pageChangedError)
        }
        if duplicateHeld {
            return .duplicateHeld
        }
        if item.currentSessionGeneration != sessionGeneration || !isCurrentInitGeneration(initGeneration) {
            guard let removed = removePendingInitExecute(id: id) else {
                // Already drained by handleInitSuccess, handleInitFailure, or session reset.
                return .queued
            }
            removed.timeoutWorkItem.cancel()
            if item.currentSessionGeneration != sessionGeneration || roktTagId != inFlight.tagId {
                return .queued
            }
            return isInitialized ? .initializedNow : .notWaiting
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + remainingTimeout, execute: timeoutWorkItem)
        RoktLogger.shared.info("Init in progress; queueing execute for up to \(remainingTimeout)s")
        return .queued
    }

    private func removePendingInitExecute(id: UUID) -> PendingInitExecute? {
        pendingInitExecutesLock.withLock {
            guard let index = pendingInitExecutes.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return pendingInitExecutes.remove(at: index)
        }
    }

    private func drainPendingInitExecutes(matchingInitGeneration initGeneration: Int) -> [PendingInitExecute] {
        pendingInitExecutesLock.withLock {
            var matched: [PendingInitExecute] = []
            var remaining: [PendingInitExecute] = []
            for item in pendingInitExecutes {
                if item.initGeneration == initGeneration {
                    matched.append(item)
                } else {
                    remaining.append(item)
                }
            }
            pendingInitExecutes = remaining
            return matched
        }
    }

    private func replayPendingInitExecutes(forTagId tagId: String?, initGeneration: Int) {
        let pending = drainPendingInitExecutes(matchingInitGeneration: initGeneration)
        for item in pending {
            item.timeoutWorkItem.cancel()
            guard item.tagId == tagId,
                  item.currentSessionGeneration == sessionGeneration,
                  item.expectedSessionGeneration == nil || item.expectedSessionGeneration == sessionGeneration else {
                continue
            }
            let checkAndReplay: () -> Void = { [weak self] in
                guard let self else { return }
                guard item.tagId == self.roktTagId,
                      item.currentSessionGeneration == self.sessionGeneration,
                      item.expectedSessionGeneration == nil || item.expectedSessionGeneration == self.sessionGeneration else {
                    return
                }
                if self.currentDateProvider() >= item.deadline {
                    RoktLogger.shared.warning("Cold-start wait budget expired before replay; failing queued execute")
                    self.emitPreExecuteFailure(
                        viewName: item.viewName,
                        onRoktEvent: item.onRoktEvent,
                        reason: Self.initTimeoutError
                    )
                    return
                }
                if !self.isCapturedPageStillActive(item) {
                    RoktLogger.shared.warning("Page changed while waiting for SDK initialization; dropping queued execute")
                    self.emitPreExecuteFailure(
                        viewName: item.viewName,
                        onRoktEvent: item.onRoktEvent,
                        reason: Self.pageChangedError
                    )
                    return
                }
                self.lastExecuteAccepted = false
                self.performExecute(
                    viewName: item.viewName,
                    attributes: item.attributes,
                    placements: item.placements,
                    config: item.config,
                    placementOptions: item.placementOptions,
                    onRoktEvent: item.onRoktEvent,
                    expectedSessionGeneration: item.expectedSessionGeneration,
                    swiftUiLayout: item.swiftUiLayout,
                    swiftUiLayoutIsReplaceable: item.swiftUiLayoutIsReplaceable
                )
            }
            if !item.hadCapturedPage || Thread.isMainThread {
                checkAndReplay()
            } else {
                DispatchQueue.main.async(execute: checkAndReplay)
            }
        }
    }

    private func failPendingInitExecutes(matchingInitGeneration initGeneration: Int, reason: String) {
        let pending = drainPendingInitExecutes(matchingInitGeneration: initGeneration)
        for item in pending {
            item.timeoutWorkItem.cancel()
            emitPreExecuteFailure(viewName: item.viewName, onRoktEvent: item.onRoktEvent, reason: reason)
        }
    }

    private func failPendingInitExecute(id: UUID, reason: String) {
        guard let item = removePendingInitExecute(id: id) else { return }
        RoktLogger.shared.warning("Timed out waiting for SDK initialization; failing queued execute")
        emitPreExecuteFailure(viewName: item.viewName, onRoktEvent: item.onRoktEvent, reason: reason)
    }

    private func cancelPendingInitExecutes() {
        let pending: [PendingInitExecute] = pendingInitExecutesLock.withLock {
            let drained = pendingInitExecutes
            pendingInitExecutes.removeAll()
            return drained
        }
        pending.forEach { $0.timeoutWorkItem.cancel() }
    }

    // Records that an attempt failed and a retry is now waiting. Returns the token that identifies that retry and its
    // place in the schedule, or nil when the retries are used up (the episode ends) or the attempt is no longer current.
    private func recordWaitingRetry(generation: Int) -> (token: Int, retryIndex: Int)? {
        initEpisodeLock.lock()
        defer { initEpisodeLock.unlock() }
        guard let episode = activeInitEpisode, episode.generation == generation else { return nil }
        guard episode.retriesScheduled < Self.initRetryDelaysSeconds.count else {
            activeInitEpisode = nil
            return nil
        }
        lastWaitingRetryToken += 1
        let retryIndex = episode.retriesScheduled
        activeInitEpisode?.retriesScheduled = retryIndex + 1
        activeInitEpisode?.requestInFlight = false
        activeInitEpisode?.lastFailureAt = RoktSDKDateHandler.currentDate()
        activeInitEpisode?.waitingRetryToken = lastWaitingRetryToken
        return (lastWaitingRetryToken, retryIndex)
    }

    // The retry timer takes the waiting retry, unless a repeat `initWith` already ran it or the init has moved on.
    private func claimWaitingRetryForTimer(token: Int) -> InitAttempt? {
        initEpisodeLock.lock()
        defer { initEpisodeLock.unlock() }
        guard let episode = activeInitEpisode, episode.waitingRetryToken == token else { return nil }
        lastInitGeneration += 1
        activeInitEpisode?.generation = lastInitGeneration
        activeInitEpisode?.requestInFlight = true
        activeInitEpisode?.waitingRetryToken = nil
        return InitAttempt(generation: lastInitGeneration, number: episode.retriesScheduled)
    }

    // Ends the episode, but only for the attempt that owns it.
    private func endInitEpisode(generation: Int) {
        initEpisodeLock.lock()
        if activeInitEpisode?.generation == generation {
            activeInitEpisode = nil
        }
        initEpisodeLock.unlock()
    }

    static func initRequestTimeout(forAttempt attempt: Int) -> TimeInterval {
        attempt == 0 ? initFirstAttemptTimeout : initRetryAttemptTimeout
    }

    static func initRetryDelay(
        forAttempt attempt: Int,
        jitterUnit: Double = Double.random(in: 0...1)
    ) -> TimeInterval {
        let base = initRetryDelaysSeconds[attempt]
        return base + base * initRetryJitterFraction * jitterUnit
    }

    // A wrong tag id or a rejected request will fail the same way every time, so only
    // rate limiting, server faults and transient transport failures are worth coming back for.
    // The retry comes later rather than at once, so an offline device is worth retrying too.
    private static func isRetryable(error: Error, statusCode: Int?) -> Bool {
        if let statusCode {
            return statusCode == rateLimitedStatusCode || statusCode == requestTimeoutStatusCode
                || (500..<600).contains(statusCode)
        }
        return NetworkRetryRules.isTransientTransportFailure(error, policy: .transientIncludingOffline)
    }

    private func defaultTxnInitService(roktTagId: String, requestTimeout: TimeInterval) -> TxnInitService {
        // Mock transports are a development-only convenience (Environment.Mock) and
        // are compiled out of release builds to keep them off the shipped SDK.
        var httpClient: HTTPClientAdapter = NetworkingHelper.shared.httpClient
        #if DEBUG
        if config.environment == .Mock { httpClient = MockTxnInitHTTPClient() }
        #endif
        return TxnInitService(
            environment: config.environment,
            accountId: roktTagId,
            sdkVersion: libraryVersion,
            layoutSchemaVersion: Self.txnLayoutSchemaVersion,
            httpClient: httpClient,
            deviceHeaders: NetworkingHelper.txnDeviceHeaders(),
            requestTimeout: requestTimeout
        )
    }

    private func defaultOffersService(roktTagId: String) -> OffersService {
        var httpClient: HTTPClientAdapter = NetworkingHelper.shared.httpClient
        #if DEBUG
        if config.environment == .Mock { httpClient = MockOffersHTTPClient() }
        #endif
        return OffersService(
            environment: config.environment,
            accountId: roktTagId,
            sdkVersion: libraryVersion,
            layoutSchemaVersion: Self.txnLayoutSchemaVersion,
            sessionManager: TxnSessionManager(roktTagId: roktTagId, store: txnSessionStore),
            httpClient: httpClient,
            deviceHeaders: NetworkingHelper.txnDeviceHeaders()
        )
    }

    private static func statusCode(from error: Error) -> Int? {
        if case TxnInitService.TxnInitError.unexpectedStatusCode(let code) = error {
            return code
        }
        return nil
    }

    // Each batch gets a fresh service instance so it rehydrates the latest persisted token.
    // When an event belongs to an earlier session than the currently stored token (for example,
    // concurrent cold-start selections that minted distinct sessions), route it through `replay`
    // so it stays stamped with its originating session rather than adopting the newer token.
    func dispatchTxnEvents(_ events: [TxnEvent], sourceSessionId: String? = nil) {
        guard !events.isEmpty, let roktTagId else { return }
        let service = makeTxnEventServiceOverride?(roktTagId) ?? defaultTxnEventService(roktTagId: roktTagId)
        Task {
            if let sourceSessionId, !sourceSessionId.isEmpty {
                let liveSessionId = await service.sessionManager.currentSessionId
                if let liveSessionId, !liveSessionId.isEmpty, liveSessionId != sourceSessionId {
                    try? await service.replay(events: events, sessionId: sourceSessionId)
                    return
                }
            }
            try? await service.send(events: events)
        }
    }

    // Replays event batches that failed to send in a previous session (offline / rate-limited),
    // dropping any past their 30-minute TTL. Called once init succeeds.
    // Each batch is replayed against the session that produced it, not the current one.
    func replayPendingTxnEvents() {
        guard let roktTagId else { return }
        for batch in txnPendingEventStore.drainValid() {
            guard let sessionId = batch.sessionId else {
                // Predates session binding; replaying would attach it to the live session.
                RoktLogger.shared.debug(
                    "Dropping \(batch.events.count) pending event(s) with no session binding"
                )
                continue
            }
            guard batch.tagId == roktTagId else {
                // Predates tag-id binding or belongs to a different account after a switch.
                RoktLogger.shared.debug(
                    "Dropping \(batch.events.count) pending event(s) not bound to the active account"
                )
                continue
            }
            replayBatch(events: batch.events, sessionId: sessionId, tagId: roktTagId)
        }
    }

    /// Replays one bound batch. Split out so tests can observe which session each batch is
    /// replayed against without standing up the network stack.
    func replayBatch(events: [TxnEvent], sessionId: String, tagId: String) {
        let service = makeTxnEventServiceOverride?(tagId) ?? defaultTxnEventService(roktTagId: tagId)
        Task { try? await service.replay(events: events, sessionId: sessionId) }
    }

    /// Ends the current Rokt session so the next placement starts a new one.
    func clearSession() {
        RoktAPIHelper.logApiCalled(Self.apiClearSessionCode)
        endSession()
        // Also clears the legacy session id and, via ManagedSession, the real-time event store.
        // `initWith` gets the same from the `storedTagId` setter on a tag change.
        sessionManager.invalidateSession()
        RoktLogger.shared.info("Session cleared; the next placement will start a new session")
    }

    /// Order matters: flushing first hands buffered events to a `TxnEventService` that captures
    /// the departing token as it is built, so they stay attributed to the customer leaving. Only
    /// then is the session wiped, synchronously, so the next placement cannot rehydrate it.
    private func endSession() {
        EventQueue.flush()
        TxnSessionManager.clearPersistedSession(store: txnSessionStore)
        // The cached experience was fetched inside the dropped session, so it goes with it.
        clearExperienceCache()
        invalidateDeferredSessionState()
    }

    private func defaultTxnEventService(roktTagId: String) -> TxnEventService {
        var httpClient: HTTPClientAdapter = NetworkingHelper.shared.httpClient
        #if DEBUG
        if config.environment == .Mock { httpClient = MockTxnInitHTTPClient() }
        #endif
        return TxnEventService(
            environment: config.environment,
            accountId: roktTagId,
            sdkVersion: libraryVersion,
            sessionManager: TxnSessionManager(roktTagId: roktTagId, store: txnSessionStore),
            httpClient: httpClient,
            deviceHeaders: NetworkingHelper.txnDeviceHeaders(),
            pendingStore: txnPendingEventStore
        )
    }

    /// Rokt developer facing execute
    ///
    /// - Parameters:
    ///   - viewName: The name that should be displayed in the widget
    ///   - attributes: A string dictionary containing the parameters that should be displayed in the widget
    ///   - placements: A dictionary of RoktEmbeddedViews with their names
    ///   - config: An object which defines RoktConfig
    ///   - placementOptions: Optional placement options containing timing data from joint SDKs
    ///   Placement and second item is widget height
    func execute(
        viewName: String? = nil,
        attributes: [String: String],
        placements: [String: RoktEmbeddedView]? = nil,
        config: RoktConfig?,
        placementOptions: RoktPlacementOptions? = nil,
        onRoktEvent: ((RoktEvent) -> Void)? = nil
    ) {
        performExecute(
            viewName: viewName,
            attributes: attributes,
            placements: placements,
            config: config,
            placementOptions: placementOptions,
            onRoktEvent: onRoktEvent,
            expectedSessionGeneration: nil
        )
    }

    private func performExecute(
        viewName: String? = nil,
        attributes: [String: String],
        placements: [String: RoktEmbeddedView]? = nil,
        config: RoktConfig?,
        placementOptions: RoktPlacementOptions? = nil,
        onRoktEvent: ((RoktEvent) -> Void)? = nil,
        expectedSessionGeneration: UInt64?,
        swiftUiLayout: LayoutLoader? = nil,
        swiftUiLayoutIsReplaceable: Bool = true
    ) {
        let composedEventHandler: (RoktEvent) -> Void = { event in
            onRoktEvent?(event)
            self.sentEventToListeners(viewName: viewName, roktEvent: event)
        }

        // Generate a unique selectionId for this execute call
        let selectionId = UUID().uuidString

        func preExecuteFailureHandler(reason: String? = nil) {
            composedEventHandler(RoktEvent.HideLoadingIndicator())
            composedEventHandler(RoktEvent.PlacementFailure(identifier: nil))
            RoktAPIHelper.sendDiagnostics(message: Self.notInitializedDiagnosticCode,
                                          callStack: reason ?? notInitializedDiagnosticReason(),
                                          severity: .info)
        }

        func onExperiencesRequestStart() {
            processedTimingsRequests?.setExperiencesRequestStartTime(selectionId: selectionId)
        }

        func onExperiencesRequestEnd() {
            processedTimingsRequests?.setExperiencesRequestEndTime(selectionId: selectionId)
            processedTimingsRequests?.setSelectionEndTime(selectionId: selectionId)
        }

        processedTimingsRequests?.resetPageTimings(selectionId: selectionId)
        processedTimingsRequests?.setSelectionStartTime(selectionId: selectionId)
        if let placementOptions = placementOptions {
            processedTimingsRequests?.setJointSdkSelectPlacements(
                selectionId: selectionId,
                timestamp: placementOptions.jointSdkSelectPlacements
            )
        }
        if let expectedSessionGeneration, expectedSessionGeneration != sessionGeneration {
            return
        }
        if isExecuting {
            RoktLogger.shared.warning("Execute called while already running")
            preExecuteFailureHandler(reason: Self.executeInProgressError)
            return
        }
        if !isInitialized {
            switch enqueueIfInitInFlight(
                viewName: viewName,
                attributes: attributes,
                placements: placements,
                config: config,
                placementOptions: placementOptions,
                expectedSessionGeneration: expectedSessionGeneration,
                onRoktEvent: onRoktEvent,
                swiftUiLayout: swiftUiLayout,
                swiftUiLayoutIsReplaceable: swiftUiLayoutIsReplaceable
            ) {
            case .queued:
                lastExecuteAccepted = true
                return
            case .initializedNow:
                if isExecuting {
                    RoktLogger.shared.warning("Execute called while already running")
                    preExecuteFailureHandler(reason: Self.executeInProgressError)
                    return
                }
            case .timedOut:
                RoktLogger.shared.warning("Cold-start wait budget already expired before SDK initialized")
                preExecuteFailureHandler(reason: Self.initTimeoutError)
                return
            case .duplicateHeld:
                RoktLogger.shared.warning("Execute called while another cold-start execute is held")
                preExecuteFailureHandler(reason: Self.executeInProgressError)
                return
            case .notWaiting:
                RoktLogger.shared.warning("Execute called while SDK not initialized")
                preExecuteFailureHandler(reason: notInitializedDiagnosticReason())
                return
            }
        }
        // Latched once per execute, after the guard so a rejected call does not consume it. It gates
        // the experience response read; view state is only restored along with a response read from
        // the cache, so a suppressed read suppresses both.
        let (requestPrivacyControl, bypassCache) = privacyControlLock.withLock { () -> (RoktPrivacyControl?, Bool) in
            let current = _privacyControl
            let bypass = mustBypassCacheOnNextExecute || pendingCacheClearCount > 0 || cacheClearFailed
            mustBypassCacheOnNextExecute = false
            hasExecutedInSession = true
            return (current, bypass)
        }
        cacheSuppressedForCurrentExecute = bypassCache
        if #available(iOS 14.5, *) {
            if !initFeatureFlags.isEnabled(.roktTrackingStatus) &&
                isPrivacyDenied(ATTrackingManager.trackingAuthorizationStatus) {
                RoktAPIHelper.sendDiagnostics(
                    message: Self.trackingConsentDiagnosticCode,
                    callStack: Self.trackingConsentError,
                    severity: .warning
                )
                preExecuteFailureHandler()
                return
            }
        }

        if attributes[keyAdsExperienceType] == valueAdsExperienceShoppable {
            guard validateShoppableAdsFeatureFlag(identifier: viewName, onFailure: composedEventHandler),
                  validateShoppableAdsPaymentExtension(identifier: viewName, onFailure: composedEventHandler) else {
                return
            }
        }

        isExecuting = true
        self.placements = placements
        if let swiftUiLayout {
            _swiftUiExecuteLayout = swiftUiLayout
            _swiftUiExecuteLayoutIsReplaceable = swiftUiLayoutIsReplaceable
        }
        let startDate = Date()
        if let tagId = roktTagId {
            lastExecuteAccepted = true
            composedEventHandler(RoktEvent.ShowLoadingIndicator())
            setSharedItems(attributes: attributes,
                           onRoktEvent: composedEventHandler, config: config)
            setEventHandler(composedEventHandler, for: selectionId)

            if #available(iOS 15, *) {
                FontManager.reRegisterFonts {
                    if let expectedSessionGeneration, expectedSessionGeneration != self.sessionGeneration {
                        self.isExecuting = false
                        self.conclude(withFailure: false, executeId: selectionId)
                        return
                    }
                    // use the available cached experience
                    let cacheAttributes = self.effectiveCacheAttributes(
                        for: attributes,
                        privacyControl: requestPrivacyControl
                    )

                    if self.shouldReadFromCache(),
                       let cachedExperience = ExperienceCacheManager.getCachedExperienceResponse(
                           viewName: viewName,
                           attributes: cacheAttributes,
                           cacheDuration: self.roktConfig.cacheConfig.cacheDuration
                       ) {
                        onExperiencesRequestEnd()
                        self.isExecuting = false

                        guard let layoutPageExecutePayload = self.processLayoutPageExecutePayload(
                            cachedExperience.experienceResponse,
                            selectionId: selectionId,
                            viewName: viewName,
                            attributes: cacheAttributes,
                            cacheGeneration: cachedExperience.generation,
                            privacyControl: requestPrivacyControl
                        ) else {
                            self.conclude(withFailure: true, executeId: selectionId)
                            return
                        }

                        RoktAPIHelper.sendDiagnostics(message: Self.cacheHitDiagnosticCode,
                                                      callStack: String(format: Self.cacheHitMessage, viewName ?? ""),
                                                      severity: .info,
                                                      additionalInfo: [
                                                          Self.cacheDurationKey: String(self.roktConfig.cacheConfig
                                                              .cacheDuration),
                                                          Self.cacheAttributesKey: Array(cacheAttributes.keys).description
                                                      ])

                        let payload = ExecutePayload(layoutPage: layoutPageExecutePayload,
                                                     startDate: startDate,
                                                     selectionId: selectionId)
                        self.show(payload)
                    } else {
                        let onSuccess: (String?) -> Void = { page in
                            onExperiencesRequestEnd()
                            self.isExecuting = false

                            if let expectedSessionGeneration,
                               expectedSessionGeneration != self.sessionGeneration {
                                self.conclude(withFailure: false, executeId: selectionId)
                                return
                            }

                            guard let page else {
                                self.conclude(withFailure: true, executeId: selectionId)
                                return
                            }
                            // A fresh response is a new experience: it gets a new generation, so no view
                            // state from an earlier response can be restored into it.
                            //
                            // A response fetched before an enricher (e.g. Apple Pay) has resolved may be
                            // missing attributes a slightly later call would include. Caching it anyway is
                            // an accepted tradeoff, not an oversight: the main fix here is keeping that
                            // check off the calling thread and starting it at SDK init, which already
                            // closes almost all of this window; see PR discussion for the decision.
                            let attributesForPluginStates = self.effectiveCacheAttributes(
                                for: attributes,
                                privacyControl: requestPrivacyControl
                            )
                            var cacheGeneration: String?
                            if self.isCacheEnabledAndConfigured(),
                               self.privacyControlMatches(requestPrivacyControl) {
                                let generation = UUID().uuidString
                                cacheGeneration = generation

                                ExperienceCacheManager.cacheExperienceResponse(
                                    viewName: viewName,
                                    attributes: attributesForPluginStates,
                                    experienceResponse: page,
                                    generation: generation
                                )
                            }

                            guard let layoutPageExecutePayload = self.processLayoutPageExecutePayload(
                                page,
                                selectionId: selectionId,
                                viewName: viewName,
                                attributes: attributesForPluginStates,
                                cacheGeneration: cacheGeneration,
                                privacyControl: requestPrivacyControl
                            ) else {
                                self.conclude(withFailure: true, executeId: selectionId)
                                return
                            }

                            let payload = ExecutePayload(
                                layoutPage: layoutPageExecutePayload,
                                startDate: startDate,
                                selectionId: selectionId
                            )
                            self.show(payload)
                        }
                        let onFailure: (Error, Int?, String) -> Void = { error, statusCode, response in
                            onExperiencesRequestEnd()
                            self.executeFailureHandler(error, statusCode, response, executeId: selectionId)
                        }

                        // pageInit timing travels in attributes; record it here since the offers service
                        // doesn't own timing extraction.
                        if let pageInitAttr = RoktAPIHelper.getPageInitData(attributes: attributes),
                           let validPageInitTime = self.processedTimingsRequests?.getValidPageInitTime(
                               selectionId: selectionId,
                               timeAsString: pageInitAttr
                           ) {
                            self.processedTimingsRequests?.setPageInitTime(
                                selectionId: selectionId,
                                time: validPageInitTime
                            )
                        }
                        let offersService = self.makeOffersServiceOverride?(tagId)
                            ?? self.defaultOffersService(roktTagId: tagId)
                        offersService.getExperienceData(
                            viewName: viewName,
                            attributes: attributes,
                            config: self.roktConfig,
                            privacyControl: requestPrivacyControl,
                            onRequestStart: onExperiencesRequestStart,
                            successLayout: onSuccess,
                            failure: onFailure
                        )
                    }
                }
            }
        } else {
            isExecuting = false
            RoktLogger.shared.error("SDK is not initialized - cannot execute")
            clearCallBacks()
            _swiftUiExecuteLayout = nil
            _swiftUiExecuteLayoutIsReplaceable = true
            composedEventHandler(RoktEvent.PlacementFailure(identifier: nil))
            RoktAPIHelper.sendDiagnostics(message: Self.notInitializedDiagnosticCode,
                                          callStack: notInitializedDiagnosticReason(),
                                          severity: .info)
            notifyExecuteIdleObservers()
        }
    }

    internal func isCacheEnabledAndConfigured(config: RoktConfig? = nil) -> Bool {
        let effectiveConfig = config ?? roktConfig
        return initFeatureFlags.isEnabled(.cacheEnabled) && effectiveConfig.cacheConfig.isCacheEnabled()
    }

    /// Gate for *reading* the experience cache; writes are unaffected.
    ///
    /// `clearSession()` empties the cache asynchronously, but this read is a direct synchronous
    /// file read — so the one-shot flag is what makes the first placement after a reset
    /// deterministically reach the network.
    private func shouldReadFromCache() -> Bool {
        !cacheSuppressedForCurrentExecute && isCacheEnabledAndConfigured()
    }

    /// - Parameter cacheGeneration: The generation of the cached response `page` belongs to, or nil when
    ///   caching is off. Its view state is restored from, and persisted to, that generation only.
    func processLayoutPageExecutePayload(_ page: String,
                                         selectionId: String,
                                         viewName: String? = nil,
                                         attributes: [String: String],
                                         cacheGeneration: String? = nil,
                                         config: RoktConfig? = nil,
                                         privacyControl: RoktPrivacyControl? = nil) -> LayoutPageExecutePayload? {
        parseLayoutPageExecutePayload(
            page,
            selectionId: selectionId,
            viewName: viewName,
            attributes: attributes,
            cacheGeneration: cacheGeneration,
            config: config,
            privacyControl: privacyControl,
            applyPageSideEffects: true
        )
    }

    internal func parseLayoutPageExecutePayload(
        _ page: String,
        selectionId: String,
        viewName: String? = nil,
        attributes: [String: String],
        cacheGeneration: String? = nil,
        config: RoktConfig? = nil,
        privacyControl: RoktPrivacyControl? = nil,
        applyPageSideEffects: Bool
    ) -> LayoutPageExecutePayload? {
        guard let pageData = page.data(using: .utf8) else {
            return nil
        }

        // Single parse: the UX helper decodes the experience response once and reports
        // the parse window; the resulting page model is reused for rendering.
        guard let parseResult = RoktUX.parseExperience(page) else {
            return nil
        }
        if applyPageSideEffects {
            sessionManager.updateSessionId(newSessionId: parseResult.sessionId)
        }

        processedTimingsRequests?.setExperienceJsonParseTimes(
            selectionId: selectionId,
            start: parseResult.parseStart,
            end: parseResult.parseEnd
        )

        guard let pageModel = parseResult.pageModel else {
            return nil
        }
        if applyPageSideEffects {
            let events = try? decodeOnSeparateThread(UntriggeredEventsContainer.self, pageData)
            if let events {
                RealTimeEventManager.shared.addUntriggeredEvents(events.untriggeredEvents)
            }
        }

        processedTimingsRequests?.setPageProperties(
            selectionId: selectionId,
            sessionId: parseResult.sessionId,
            pageId: pageModel.pageId,
            pageInstanceGuid: pageModel.pageInstanceGuid
        )

        if let cacheGeneration {
            // Use the request's privacy-control snapshot so mid-request flag changes cannot
            // shift the view-state cache key away from the key used for the response.
            let cacheAttributes = effectiveCacheAttributes(
                for: attributes,
                privacyControl: privacyControl,
                config: config
            )
            let experiencesViewState = ExperienceCacheManager.getCachedExperiencesViewState(
                viewName: viewName, attributes: cacheAttributes, generation: cacheGeneration
            )
            // Placements from this response share one set, seeded from the cache, and keep it even when
            // a later execute replaces the shared dedup set, so what they persist never shrinks.
            let placementSentEventHashes = cachedGenerationSentEventHashesLock.withLock { () -> ThreadSafeSet<String> in
                if let current = cachedGenerationSentEventHashes, current.generation == cacheGeneration {
                    return current.hashes
                }
                let hashes = ThreadSafeSet(Array(experiencesViewState?.sentEventHashes ?? .init()))
                cachedGenerationSentEventHashes = (generation: cacheGeneration, hashes: hashes)
                return hashes
            }
            sentEventHashes = placementSentEventHashes

            let pluginViewStates = getLayoutPluginViewStates(pageModel: pageModel,
                                                             viewName: viewName,
                                                             attributes: cacheAttributes,
                                                             generation: cacheGeneration)

            func onPluginViewStateChange(_ pluginViewStateUpdates: RoktPluginViewState) {
                ExperienceCacheManager.updatePluginViewStateCache(
                    viewName: viewName,
                    attributes: cacheAttributes,
                    generation: cacheGeneration,
                    updateStates: pluginViewStateUpdates
                )
            }

            let cacheProperties = LayoutPageCacheProperties(
                viewName: viewName,
                experienceCacheAttributes: cacheAttributes,
                generation: cacheGeneration,
                pluginViewStates: pluginViewStates,
                onPluginViewStateChange: onPluginViewStateChange,
                sentEventHashes: placementSentEventHashes
            )
            return LayoutPageExecutePayload(pageModel: pageModel,
                                            cacheProperties: cacheProperties)
        } else {
            // No cache: scope event de-duplication to this execute. The cache branch above
            // seeds `sentEventHashes` per view; without a reset here the set is only ever
            // (re)initialised on the cache path, so for non-cached executes it accumulates
            // hashes for the whole process lifetime — growing unbounded and, when an event
            // hash repeats across executes (e.g. a reused session id), silently dropping
            // events that were already "sent" by an earlier, unrelated execute.
            sentEventHashes = ThreadSafeSet()
            return LayoutPageExecutePayload(pageModel: pageModel,
                                            cacheProperties: nil)
        }
    }

    private func getLayoutPluginViewStates(pageModel: RoktUXPageModel,
                                           viewName: String?,
                                           attributes: [String: String],
                                           generation: String) -> [RoktPluginViewState]? {
        guard let layoutPlugins = pageModel.layoutPlugins else { return nil }
        return layoutPlugins.compactMap { (plugin) -> RoktPluginViewState? in
            return ExperienceCacheManager.getOrCreateCachedPluginViewState(
                pluginId: plugin.pluginId, viewName: viewName, attributes: attributes, generation: generation
            )
        }
    }

    @discardableResult
    func swiftUiExecute(
        viewName: String? = nil,
        attributes: [String: String],
        layout: LayoutLoader? = nil,
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
        onRoktEvent: ((RoktEvent) -> Void)? = nil,
        replaceInFlightLayout: Bool = true,
        onIdleRetry: (() -> Void)? = nil,
        expectedSessionGeneration: UInt64? = nil
    ) -> Bool {
        RoktAPIHelper.logApiCalled(Self.apiLayoutCode, [
            "hasConfig": "\(config != nil)",
            "colorMode": config?.colorModeDiagnosticValue ?? "none",
            "cacheEnabled": "\(config?.cacheConfig.isCacheEnabled() == true)",
            "attributeCount": "\(attributes.count)"
        ])
        enum SwiftUiExecuteGate {
            case staleSession
            case busy
            case ready
        }
        let gate: SwiftUiExecuteGate = executeIdleObserversLock.withLock {
            if let expectedSessionGeneration, expectedSessionGeneration != _sessionGeneration {
                return .staleSession
            }
            if isExecuting {
                if let onIdleRetry {
                    executeIdleObservers.append(ExecuteIdleObserver(
                        tagId: roktTagId,
                        sessionGeneration: _sessionGeneration,
                        handler: onIdleRetry
                    ))
                }
                return .busy
            }
            return .ready
        }
        switch gate {
        case .staleSession:
            return false
        case .busy:
            if replaceInFlightLayout && _swiftUiExecuteLayoutIsReplaceable {
                _swiftUiExecuteLayout = layout
            }
            if onIdleRetry != nil {
                return false
            }
            performExecute(
                viewName: viewName,
                attributes: attributes,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: { roktEvent in
                    onRoktEvent?(roktEvent)
                },
                expectedSessionGeneration: expectedSessionGeneration
            )
            return false
        case .ready:
            break
        }
        if isInitialized {
            _swiftUiExecuteLayout = layout
            _swiftUiExecuteLayoutIsReplaceable = replaceInFlightLayout
        }
        lastExecuteAccepted = false
        performExecute(
            viewName: viewName,
            attributes: attributes,
            config: config,
            placementOptions: placementOptions,
            onRoktEvent: { roktEvent in
                onRoktEvent?(roktEvent)
            },
            expectedSessionGeneration: expectedSessionGeneration,
            swiftUiLayout: layout,
            swiftUiLayoutIsReplaceable: replaceInFlightLayout
        )
        if !lastExecuteAccepted {
            _swiftUiExecuteLayout = nil
            _swiftUiExecuteLayoutIsReplaceable = true
        }
        return lastExecuteAccepted
    }

    /// Fetches a placement selection for ``PlacementPageStore`` without mutating the global
    /// `isExecuting`, `roktConfig`, `placements`, `roktEvent`, or `_swiftUiExecuteLayout` state.
    internal func fetchPlacementPage(
        selectionId: String,
        viewName: String,
        attributes: [String: String],
        config: RoktConfig,
        placementOptions: RoktPlacementOptions?,
        requestPrivacyControl: RoktPrivacyControl?,
        bypassCache: Bool,
        cacheAttributes: [String: String],
        eventHandler: @escaping (RoktEvent) -> Void,
        shouldProceed: @escaping () -> Bool,
        completion: @escaping (PlacementPageFetchResult) -> Void
    ) {
        RoktAPIHelper.logApiCalled(Self.apiLayoutCode, [
            "hasConfig": "true",
            "colorMode": config.colorModeDiagnosticValue,
            "cacheEnabled": "\(config.cacheConfig.isCacheEnabled())",
            "attributeCount": "\(attributes.count)"
        ])

        processedTimingsRequests?.resetPageTimings(selectionId: selectionId)
        processedTimingsRequests?.setSelectionStartTime(selectionId: selectionId)
        if let placementOptions {
            processedTimingsRequests?.setJointSdkSelectPlacements(
                selectionId: selectionId,
                timestamp: placementOptions.jointSdkSelectPlacements
            )
        }

        guard isInitialized, let tagId = roktTagId else {
            RoktLogger.shared.warning("PlacementPageStore execute called while SDK not initialized")
            RoktAPIHelper.sendDiagnostics(
                message: Self.notInitializedDiagnosticCode,
                callStack: notInitializedDiagnosticReason(),
                severity: .info
            )
            completion(.failure(.transient, emitFailureEvent: true))
            return
        }

        if #available(iOS 14.5, *) {
            if !initFeatureFlags.isEnabled(.roktTrackingStatus) &&
                isPrivacyDenied(ATTrackingManager.trackingAuthorizationStatus) {
                RoktAPIHelper.sendDiagnostics(
                    message: Self.trackingConsentDiagnosticCode,
                    callStack: Self.trackingConsentError,
                    severity: .warning
                )
                completion(.failure(.transient, emitFailureEvent: true))
                return
            }
        }

        if attributes[keyAdsExperienceType] == valueAdsExperienceShoppable {
            guard validateShoppableAdsFeatureFlag(identifier: viewName, onFailure: eventHandler),
                  validateShoppableAdsPaymentExtension(identifier: viewName, onFailure: eventHandler) else {
                // Prerequisite failures (e.g. payment extension registered later) stay retryable.
                completion(.failure(.transient, emitFailureEvent: false))
                return
            }
        }

        eventHandler(RoktEvent.ShowLoadingIndicator())
        guard shouldProceed() else { return }
        processedEvents = PlatformEventProcessor(stateBagManager: stateManager)
        fontDiagnostics = FontDiagnosticsViewModel()

        FontManager.reRegisterFonts {
            guard shouldProceed() else { return }
            if !bypassCache,
               self.isCacheEnabledAndConfigured(config: config),
               let cachedExperience = ExperienceCacheManager.getCachedExperienceResponse(
                   viewName: viewName,
                   attributes: cacheAttributes,
                   cacheDuration: config.cacheConfig.cacheDuration
               ) {
                self.processedTimingsRequests?.setExperiencesRequestEndTime(selectionId: selectionId)
                self.processedTimingsRequests?.setSelectionEndTime(selectionId: selectionId)
                RoktAPIHelper.sendDiagnostics(
                    message: Self.cacheHitDiagnosticCode,
                    callStack: String(format: Self.cacheHitMessage, viewName),
                    severity: .info,
                    additionalInfo: [
                        Self.cacheDurationKey: String(config.cacheConfig.cacheDuration),
                        Self.cacheAttributesKey: Array(cacheAttributes.keys).description
                    ]
                )
                completion(.success(
                    rawJson: cachedExperience.experienceResponse,
                    cacheGeneration: cachedExperience.generation,
                    isCacheHit: true
                ))
                return
            }

            if let pageInitAttr = RoktAPIHelper.getPageInitData(attributes: attributes),
               let validPageInitTime = self.processedTimingsRequests?.getValidPageInitTime(
                   selectionId: selectionId,
                   timeAsString: pageInitAttr
               ) {
                self.processedTimingsRequests?.setPageInitTime(
                    selectionId: selectionId,
                    time: validPageInitTime
                )
            }

            guard shouldProceed() else { return }
            let offersService = self.makeOffersServiceOverride?(tagId)
                ?? self.defaultOffersService(roktTagId: tagId)
            offersService.getExperienceData(
                viewName: viewName,
                attributes: attributes,
                config: config,
                privacyControl: requestPrivacyControl,
                onRequestStart: {
                    self.processedTimingsRequests?.setExperiencesRequestStartTime(selectionId: selectionId)
                },
                successLayout: { page in
                    self.processedTimingsRequests?.setExperiencesRequestEndTime(selectionId: selectionId)
                    self.processedTimingsRequests?.setSelectionEndTime(selectionId: selectionId)
                    guard let page else {
                        completion(.failure(.noOffers, emitFailureEvent: true))
                        return
                    }
                    completion(.success(rawJson: page, cacheGeneration: nil, isCacheHit: false))
                },
                failure: { error, statusCode, response in
                    self.processedTimingsRequests?.setExperiencesRequestEndTime(selectionId: selectionId)
                    self.processedTimingsRequests?.setSelectionEndTime(selectionId: selectionId)
                    if let code = statusCode, code != 429 {
                        self.sendDiagnostics(
                            Self.executeDiagnosticCode,
                            error: error,
                            statusCode: statusCode,
                            response: response
                        )
                    }
                    completion(.failure(.transient, emitFailureEvent: true))
                }
            )
        }
    }

    internal func handleStoreRoktUXEvent(_ executeId: String, uxEvent: RoktUXEvent) {
        guard isStoreExecute(executeId) else { return }
        callOnRoktUXEvent(executeId, uxEvent: uxEvent)
    }

    internal func handleStorePlatformEvent(
        _ executeId: String,
        payload: [String: Any],
        cacheProperties: LayoutPageCacheProperties?
    ) {
        let effectivePayload: [String: Any]
        switch storePlatformEventRoute(for: executeId) {
        case .none:
            return
        case .all:
            effectivePayload = payload
        case .purchaseFinalizationOnly:
            guard let filtered = filterPurchaseFinalizationEvents(in: payload) else { return }
            effectivePayload = filtered
        }
        processedEvents?.process(
            effectivePayload,
            executeId: executeId,
            cacheProperties: cacheProperties
        )
    }

    /// Renders a placement page payload for ``PlacementPageStore`` using page-scoped config and
    /// `SlotLoaderProxy` loaders keyed by exact `targetElementSelector`.
    internal func renderPlacementPage(
        layoutPage: LayoutPageExecutePayload,
        startDate: Date,
        executeId: String,
        attributes: [String: String],
        config: RoktConfig,
        layoutLoaders: [String: LayoutLoader]?,
        eventHandler: @escaping (RoktEvent) -> Void
    ) {
        registerStoreExecuteState(executeId, attributes: attributes)
        setEventHandler(eventHandler, for: executeId)
        let uxHelper = RoktUX()
        initialStateBag(uxHelper: uxHelper, selectionId: executeId, onRoktEvent: eventHandler)
        let optionalLoaders: [String: LayoutLoader?]? = layoutLoaders?.mapValues { $0 }
        uxHelper.loadLayout(
            startDate: startDate,
            pageModel: layoutPage.pageModel,
            layoutPluginViewStates: layoutPage.cacheProperties?.pluginViewStates,
            layoutLoaders: optionalLoaders,
            config: config.getUXConfig(),
            onEmbeddedSizeChange: { [weak self] selectedPlacementName, widgetHeight in
                guard let self, self.isStoreExecute(executeId) else { return }
                self.callOnEmbeddedSizeChange(
                    executeId,
                    selectedPlacementName: selectedPlacementName,
                    widgetHeight: widgetHeight
                )
            },
            onRoktUXEvent: { [weak self] uxEvent in
                self?.handleStoreRoktUXEvent(executeId, uxEvent: uxEvent)
            },
            onRoktPlatformEvent: { [weak self] payload in
                self?.handleStorePlatformEvent(
                    executeId,
                    payload: payload,
                    cacheProperties: layoutPage.cacheProperties
                )
            },
            onPluginViewStateChange: { [weak self] pluginViewState in
                guard let self, self.isStoreExecute(executeId) else { return }
                layoutPage.cacheProperties?.onPluginViewStateChange?(pluginViewState)
            }
        )
    }

    internal func executeFailureHandler(_ error: Error,
                                        _ statusCode: Int?,
                                        _ response: String,
                                        executeId: String? = nil) {
        isExecuting = false
        // Don't report diagnostics for 429 (Too Many Requests) status code
        if let code = statusCode, code != 429 {
            sendDiagnostics(Self.executeDiagnosticCode, error: error, statusCode: statusCode, response: response)
        }
        conclude(withFailure: true, executeId: executeId)
    }

    func mapEvents(
        viewName: String = "",
        isGlobal: Bool = false,
        onEvent: ((RoktEvent) -> Void)?
    ) {
        if isGlobal, viewName.isEmpty {
            if let onEvent {
                addGlobalEventListener(onEvent)
            } else {
                removeAllGlobalEventListeners()
            }
        } else {
            roktEventMap[viewName] = onEvent
        }
    }

    /// Default local TTL when a partner handoff omits expiry or supplies a past `expiresAt`
    /// (aligned with Web's rolling 30-minute transactions token window).
    private static let partnerSessionTokenDefaultTTL: TimeInterval = 30 * 60

    func setSession(_ session: RoktSession) {
        guard let roktTagId,
              !session.sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !session.sessionToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            RoktLogger.shared.warning(
                "Rokt.setSession ignored: SDK must be initialized and sessionId/sessionToken must be non-empty."
            )
            return
        }

        let persistedSessionId: String? = {
            guard TxnSessionPersistence.isBound(to: roktTagId, store: txnSessionStore) else {
                return nil
            }
            return TxnSessionPersistence.readRaw(store: txnSessionStore).sessionId
        }()
        let previousSessionId = persistedSessionId ?? sessionManager.getCurrentSessionIdWithoutExpiring()
        let now = Date()
        let expiresAtMs = Self.resolvedPartnerExpiresAtMilliseconds(
            session.expiresAt?.int64Value,
            token: session.sessionToken,
            now: now
        )
        let sessionToken = TxnSessionToken(token: session.sessionToken, expiresAt: expiresAtMs)
        TxnSessionManager.seedPersistedSession(
            roktTagId: roktTagId,
            sessionId: session.sessionId,
            sessionToken: sessionToken,
            store: txnSessionStore,
            now: now
        )
        sessionManager.updateSessionId(newSessionId: session.sessionId)
        if previousSessionId != session.sessionId {
            invalidateDeferredSessionState()
        }
    }

    func getSession() -> RoktSession? {
        guard let roktTagId else {
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: SDK must be initialized."
            )
            return nil
        }

        let store = txnSessionStore
        guard TxnSessionPersistence.isBound(to: roktTagId, store: store) else {
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: no session is present."
            )
            return nil
        }

        var snapshot = TxnSessionPersistence.readRaw(store: store)
        guard let sessionId = snapshot.sessionId,
              !sessionId.isEmpty,
              let token = snapshot.token,
              !token.isEmpty
        else {
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: no session is present."
            )
            return nil
        }

        // An absent expiry key is not a verdict on the session: the store writes its keys one at a time,
        // so a read between the token write and the expiry write must return nil without touching it.
        guard let rawExpiry = store.string(forKey: TxnSessionStoreKeys.expiresAt), !rawExpiry.isEmpty else {
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: no session is present."
            )
            return nil
        }
        // The expiry landed after the snapshot was taken: a write was in progress. Read the session again so
        // the expiry decision below sees the same write the expiry came from, not a half-written session.
        if snapshot.expiresAt == nil {
            snapshot = TxnSessionPersistence.readRaw(store: store)
        }

        // A present but unreadable or out-of-range expiry is corrupt and cleared; a valid
        // expired session returns nil while leaving the persisted pair intact for cart requests.
        guard let storedExpiresAt = snapshot.expiresAt else {
            TxnSessionPersistence.clear(store: store)
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: persisted session expiry is invalid."
            )
            return nil
        }
        let effectiveExpiresAt = TxnSessionPersistence.jwtExpirationDate(token)
            .map { min(storedExpiresAt, $0) } ?? storedExpiresAt
        if TxnSessionPersistence.isExpired(expiresAt: effectiveExpiresAt, clock: Date.init) {
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: session token is expired."
            )
            return nil
        }
        guard let expiresAtMs = TxnSessionPersistence.epochMilliseconds(effectiveExpiresAt) else {
            TxnSessionPersistence.clear(store: store)
            RoktLogger.shared.warning(
                "Rokt.getSession returned nil: persisted session expiry is invalid."
            )
            return nil
        }
        return RoktSession(
            sessionId: sessionId,
            sessionToken: token,
            expiresAtMilliseconds: expiresAtMs
        )
    }

    /// Session id for the diagnostics/timings header, or nil when no unexpired session is bound.
    ///
    /// Deliberately not used by ``getSessionId()``: that reports whatever the partner last set,
    /// which carries no expiry to gate on.
    func currentValidSessionId(clock: () -> Date = Date.init) -> String? {
        guard let roktTagId else { return nil }
        return TxnSessionManager.currentValidSessionId(
            roktTagId: roktTagId,
            store: txnSessionStore,
            clock: clock
        )
    }

    /// Session id and stored JWT for cart headers, or nil when no session is bound.
    func currentValidCartSession(tagId: String? = nil) -> TxnCartSessionHeaders? {
        guard let effectiveTagId = tagId ?? roktTagId else { return nil }
        return TxnSessionManager.currentValidCartSession(
            roktTagId: effectiveTagId,
            store: txnSessionStore
        )
    }

    /// Uses a future partner-supplied expiry when present; when expiry is omitted, uses the
    /// JWT's own `exp` claim if present and in the future; otherwise (or when already past)
    /// falls back to now + ``partnerSessionTokenDefaultTTL``. An expiry further out than
    /// `TxnSessionPersistence.maxTokenTTL` is capped when the session is seeded.
    private static func resolvedPartnerExpiresAtMilliseconds(
        _ expiresAtMilliseconds: Int64?,
        token: String,
        now: Date = Date()
    ) -> Int64 {
        let defaultMs = Int64(
            now.addingTimeInterval(partnerSessionTokenDefaultTTL).timeIntervalSince1970 * 1000
        )
        guard let expiresAtMilliseconds else {
            if let jwtExp = TxnSessionPersistence.jwtExpirationDate(token),
               !TxnSessionPersistence.isExpired(expiresAt: jwtExp, clock: { now }),
               let jwtExpMs = TxnSessionPersistence.epochMilliseconds(jwtExp) {
                return jwtExpMs
            }
            return defaultMs
        }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(expiresAtMilliseconds)/1000)
        if TxnSessionPersistence.isExpired(expiresAt: expiresAt, clock: { now }) {
            return defaultMs
        }
        return expiresAtMilliseconds
    }

    func setSessionId(sessionId: String) {
        guard !sessionId.isEmpty else {
            return
        }
        RoktAPIHelper.logApiCalled(Self.apiSetSessionIdCode)
        sessionManager.updateSessionId(newSessionId: sessionId)
    }

    func getSessionId() -> String? {
        let sessionId = sessionManager.getCurrentSessionIdWithoutExpiring()
        RoktAPIHelper.logApiCalled(Self.apiGetSessionIdCode, ["hasSession": "\(sessionId != nil)"])
        return sessionId
    }

    // MARK: - Payment Extension

    /// Register a payment extension for Shoppable Ads.
    func registerPaymentExtension(_ paymentExtension: PaymentExtension, config: [String: String]) {
        RoktAPIHelper.logApiCalled(Self.apiRegisterPaymentExtensionCode, ["hasConfig": "\(!config.isEmpty)"])
        if !paymentOrchestrator.register(paymentExtension, config: config) {
            RoktLogger.shared.error("Rokt: Failed to register payment extension: \(paymentExtension.id)")
            RoktAPIHelper.sendDiagnostics(
                message: PaymentOrchestrator.devicePayErrorCode,
                callStack: "Failed to register payment extension: \(paymentExtension.id)",
                severity: .warning
            )
        }
    }

    /// Forward a URL to registered payment extensions.
    @discardableResult
    func handleURLCallback(with url: URL) -> Bool {
        let handled = paymentOrchestrator.handleURLCallback(with: url)
        RoktAPIHelper.logApiCalled(Self.apiHandleURLCallbackCode, ["handled": "\(handled)"])
        return handled
    }

    // MARK: - Shoppable Ads

    private let keyAdsExperienceType = "adsExperience"
    private let valueAdsExperienceShoppable = "shoppable"

    /// Display a Shoppable Ads overlay placement.
    func selectShoppableAds(
        identifier: String,
        attributes: [String: String],
        config: RoktConfig?,
        onRoktEvent: ((RoktEvent) -> Void)?
    ) {
        RoktAPIHelper.logApiCalled(Self.apiSelectShoppableAdsCode, [
            "hasConfig": "\(config != nil)",
            "colorMode": config?.colorModeDiagnosticValue ?? "none",
            "cacheEnabled": "\(config?.cacheConfig.isCacheEnabled() == true)",
            "attributeCount": "\(attributes.count)"
        ])
        if isInitialized && !validateShoppableAdsFeatureFlag(identifier: identifier, onFailure: onRoktEvent) { return }
        guard validateShoppableAdsPaymentExtension(identifier: identifier, onFailure: onRoktEvent) else { return }

        var enrichedAttributes = attributes
        if enrichedAttributes[keyAdsExperienceType] == nil {
            enrichedAttributes[keyAdsExperienceType] = valueAdsExperienceShoppable
        }

        // Reuse the existing execute flow — backend routes based on placement config
        execute(
            viewName: identifier,
            attributes: enrichedAttributes,
            placements: nil,
            config: config,
            placementOptions: nil,
            onRoktEvent: onRoktEvent
        )
    }

    private func validateShoppableAdsFeatureFlag(identifier: String?, onFailure: ((RoktEvent) -> Void)?) -> Bool {
        guard initFeatureFlags.isShoppableAdsEnabled() else {
            RoktLogger.shared.verbose(
                "Rokt: Shoppable Ads feature flags are disabled for this account."
            )
            onFailure?(RoktEvent.PlacementFailure(identifier: identifier))
            return false
        }
        return true
    }

    private func validateShoppableAdsPaymentExtension(identifier: String?, onFailure: ((RoktEvent) -> Void)?) -> Bool {
        guard paymentOrchestrator.hasRegisteredExtension else {
            RoktLogger.shared.error(
                "Rokt: No PaymentExtension registered. Call registerPaymentExtension() before using Shoppable Ads."
            )
            onFailure?(RoktEvent.PlacementFailure(identifier: identifier))
            return false
        }
        return true
    }

    private func decodeOnSeparateThread<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        var result: Result<T, Error>?
        let semaphore = DispatchSemaphore(value: 0)

        let decodingThread = Thread {
            defer { semaphore.signal() }
            do {
                let decoded = try JSONDecoder().decode(type, from: data)
                result = .success(decoded)
            } catch {
                result = .failure(error)
            }
        }
        decodingThread.name = "com.rokt.decoder"
        decodingThread.stackSize = max(decodingThread.stackSize, 8 * 1024 * 1024)
        decodingThread.qualityOfService = Thread.current.qualityOfService
        decodingThread.start()

        semaphore.wait()

        switch result {
        case .success(let decoded):
            return decoded
        case .failure(let error):
            throw error
        case .none:
            throw RoktError("Decoding failed")
        }
    }
}

struct ExecutePayload {
    let layoutPage: LayoutPageExecutePayload?
    let startDate: Date
    let selectionId: String
}

struct LayoutPageExecutePayload {
    /// Pre-parsed experience page model; rendering reuses it so the
    /// experience response is decoded exactly once.
    let pageModel: RoktUXPageModel
    let cacheProperties: LayoutPageCacheProperties?
}

struct LayoutPageCacheProperties {
    let viewName: String?
    // Snapshot aligned with cache-attribute keys for this execute (see effectiveCacheAttributes).
    let experienceCacheAttributes: [String: String]
    // The cached response this page's view state belongs to.
    let generation: String
    let pluginViewStates: [RoktPluginViewState]?
    let onPluginViewStateChange: ((RoktPluginViewState) -> Void)?
    // Hashes of the events sent by placements rendered from this cached response, seeded from the
    // cache. Persisted instead of the shared dedup set, which a later execute may replace.
    var sentEventHashes: ThreadSafeSet<String> = ThreadSafeSet()
}
