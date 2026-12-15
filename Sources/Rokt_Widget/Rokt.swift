import Foundation
import UIKit
@_exported import RoktContracts
internal import RoktUXHelper

/// Rokt class to initialize and display Rokt's widget
@objcMembers
@objc public class Rokt: NSObject {
    static let shared = Rokt()
    var roktImplementation = RoktInternalImplementation()

    // MARK: - Rokt internal usage functions

    public static func setFrameworkType(frameworkType: RoktFrameworkType) {
        shared.roktImplementation.setFrameworkType(frameworkType)
    }

    /// Rokt internal: sets the wrapper framework and its version when integrating via the mParticle kit.
    ///
    /// - Parameters:
    ///   - frameworkType: The cross-platform wrapper the app uses
    ///   - wrapperSdkVersion: The version of the mParticle wrapper SDK, sent as `rokt-mparticle-wrapper-sdk-version`
    ///     while Rokt is loaded through the mParticle kit
    public static func setFrameworkType(frameworkType: RoktFrameworkType, wrapperSdkVersion: String) {
        shared.roktImplementation.setFrameworkType(frameworkType, wrapperSdkVersion: wrapperSdkVersion)
    }

    /// Rokt internal developer facing initializer when integrating via the MParticle kit
    ///
    /// - Parameters:
    ///   - roktTagId: The tag id provided by Rokt, associated with your account.
    ///   - mParticleSdkVersion: The version of the mParticle SDK used to load Rokt mParticle kit
    ///   - mParticleKitVersion: The version of the mParticle kit used to load Rokt
    public static func initWith(
        roktTagId: String,
        mParticleSdkVersion: String,
        mParticleKitVersion: String
    ) {
        initWith(
            roktTagId: roktTagId,
            mParticleSdkVersion: mParticleSdkVersion,
            mParticleKitVersion: mParticleKitVersion,
            mParticleWrapperSdkVersion: nil
        )
    }

    /// Rokt internal developer facing initializer when integrating via the mParticle kit inside a wrapper SDK
    ///
    /// - Parameters:
    ///   - roktTagId: The tag id provided by Rokt, associated with your account.
    ///   - mParticleSdkVersion: The version of the mParticle SDK used to load Rokt mParticle kit
    ///   - mParticleKitVersion: The version of the mParticle kit used to load Rokt
    ///   - mParticleWrapperSdkVersion: The version of the mParticle wrapper SDK (React Native, Cordova, Flutter,
    ///     MAUI), or nil when the app uses the mParticle SDK directly
    public static func initWith(
        roktTagId: String,
        mParticleSdkVersion: String,
        mParticleKitVersion: String,
        mParticleWrapperSdkVersion: String?
    ) {
        if let mParticleWrapperSdkVersion {
            NetworkingHelper.updateMParticleWrapperSdkVersion(mParticleWrapperSdkVersion)
        }

        let mParticleKitDetails = MParticleKitDetails(
            sdkVersion: mParticleSdkVersion,
            kitVersion: mParticleKitVersion
        )

        shared.roktImplementation.initWith(
            roktTagId: roktTagId,
            mParticleKitDetails: mParticleKitDetails
        )
    }

    /// Logs a public mParticle API call as an INFO diagnostic. Called only by the mParticle Rokt
    /// kit, and only when the kit is active — so nothing is logged when the kit isn't integrated.
    ///
    /// - Parameters:
    ///   - code: A bounded, non-PII identifier in uppercase SNAKE_CASE (e.g. `"LOG_EVENT"`),
    ///     wrapped for the wire as `[MP_API_<code>]`. Malformed codes are dropped. Never pass any
    ///     argument data (event/screen names, attribute values, URLs, identities) — the code alone.
    ///   - additionalInfo: Optional non-PII booleans/counts/enums as strings. Empty for core
    ///     mParticle APIs (identity only).
    public static func logMParticleApiCall(_ code: String, additionalInfo: [String: String] = [:]) {
        guard RoktInternalImplementation.isValidMParticleApiCode(code) else { return }
        shared.roktImplementation.logApiCallBuffered("[MP_API_\(code)]", additionalInfo)
    }

    // MARK: - Rokt public functions

    /// Function to initialize the Rokt SDK
    ///
    /// - Parameters:
    ///   - roktTagId: The tag ID provided by your dedicated Rokt team
    public static func initWith(roktTagId: String) {
        RoktLogger.shared.info("Initializing Rokt SDK")
        shared.roktImplementation.initWith(roktTagId: roktTagId, mParticleKitDetails: nil)
    }

    /// Select the most relevant placements for your users
    ///
    /// - Parameters:
    ///   - identifier: The identifier for the view / page where you're displaying the placement
    ///   - attributes: A string dictionary containing the attributes to select the best placements
    ///   - placements: A dictionary of RoktEmbeddedViews with their names
    ///   - config: An object which defines RoktConfig
    ///   - placementOptions: (Internal use only) Placement options containing timing data from joint SDKs
    ///   - onEvent: Function to execute when some events triggered, the first item is RoktEvent
    public static func selectPlacements(
        identifier: String,
        attributes: [String: String],
        placements: [String: RoktEmbeddedView]? = nil,
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil
    ) {
        RoktAPIHelper.logApiCalled(RoktInternalImplementation.apiSelectPlacementsCode, [
            "embedded": "\(placements != nil)",
            "hasConfig": "\(config != nil)",
            "colorMode": config?.colorModeDiagnosticValue ?? "none",
            "cacheEnabled": "\(config?.cacheConfig.isCacheEnabled() == true)",
            "hasPlacementOptions": "\(placementOptions != nil)",
            "attributeCount": "\(attributes.count)"
        ])
        shared.roktImplementation.execute(
            viewName: identifier,
            attributes: attributes,
            placements: placements,
            config: config,
            placementOptions: placementOptions,
            onRoktEvent: { roktEvent in
                onEvent?(roktEvent)
            }
        )
    }

    /// Select the most relevant placements for your users
    ///
    /// - Parameters:
    ///   - identifier: The identifier for the view / page where you're displaying the placement
    ///   - attributes: A string dictionary containing the attributes to select the best placements
    ///   - placements: A dictionary of RoktEmbeddedViews with their names
    ///   - onEvent: Function to execute when some events triggered, the first item is RoktEvent
    public static func selectPlacements(
        identifier: String,
        attributes: [String: String],
        placements: [String: RoktEmbeddedView]? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil
    ) {
        selectPlacements(
            identifier: identifier,
            attributes: attributes,
            placements: placements,
            config: nil,
            placementOptions: nil,
            onEvent: onEvent,
        )
    }

    /// Close any active placements of the following styles: overlay, lightbox, bottomsheet
    public static func close() {
        shared.roktImplementation.close()
    }

    /// Sets the log level for Rokt SDK console output.
    ///
    /// This explicitly propagates the log level to the underlying UX Helper,
    /// ensuring consistent logging behavior across all Rokt components.
    ///
    /// - Parameter logLevel: The minimum log level to display. Default is `.none`.
    ///
    /// Example:
    /// ```swift
    /// Rokt.setLogLevel(.debug)
    /// ```
    public static func setLogLevel(_ logLevel: RoktLogLevel) {
        RoktLogger.shared.logLevel = logLevel
        if #available(iOS 15.0, *) {
            RoktUX.setLogLevel(logLevel.toUXLogLevel())
        }
    }

    /// Rokt developer facing events subscription
    ///
    /// - Parameters:
    ///   - identifier: The identifier for the view / page where you're displaying the placement
    ///   - onEvent: Function to execute when some events triggered, the first item is RoktEvent
    public static func events(identifier: String, onEvent: ((RoktEvent) -> Void)?) {
        RoktAPIHelper.logApiCalled(RoktInternalImplementation.apiEventsCode)
        shared.roktImplementation.mapEvents(viewName: identifier, onEvent: onEvent)
    }

    /// Receive a stream of events generated by the Rokt SDK from all sources
    /// Additional events that are not associated with a view (such as InitComplete) will also be delivered
    ///
    /// - Parameters:
    ///   - onEvent: Function to execute when some events triggered, the first item is RoktEvent
    public static func globalEvents(onEvent: @escaping ((RoktEvent) -> Void)) {
        // Buffered: globalEvents is usually subscribed before init (to catch InitComplete).
        shared.roktImplementation.logApiCallBuffered(RoktInternalImplementation.apiGlobalEventsCode)
        shared.roktImplementation.mapEvents(isGlobal: true, onEvent: onEvent)
    }

    public static func setEnvironment(environment: RoktEnvironment) {
        config = Configuration(environment: Configuration.getEnvironment(environment))
    }

    /// Routes all Rokt SDK requests through a custom CNAME domain.
    /// Must be called before `initWith(roktTagId:)`.
    /// Non-HTTPS URLs or URLs with a missing/empty host are rejected with a warning.
    /// Any path, query, or fragment on the URL is ignored — only the scheme, host, and port are used.
    public static func setCustomBaseURL(_ url: URL) {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            RoktLogger.shared.warning("Rokt: custom base URL must use HTTPS and include a valid host - ignored.")
            return
        }
        shared.roktImplementation.logApiCallBuffered(RoktInternalImplementation.apiSetCustomBaseURLCode)
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = url.port
        config = Configuration(environment: .custom(baseURL: components.string ?? url.absoluteString))
    }

    /// Register a payment extension for Shoppable Ads.
    ///
    /// The partner passes configuration (e.g. Stripe publishable key) at runtime.
    /// Must be called before `selectShoppableAds()`.
    ///
    /// - Parameters:
    ///   - paymentExtension: The payment extension to register (e.g. `RoktPaymentExtension`)
    ///   - config: Configuration dictionary (e.g. `["stripeKey": "pk_live_..."]`)
    public static func registerPaymentExtension(
        _ paymentExtension: PaymentExtension,
        config: [String: String] = [:]
    ) {
        shared.roktImplementation.registerPaymentExtension(paymentExtension, config: config)
    }

    /// Sets the host app’s **bare** custom URL scheme (e.g. `"myapp"`, no `://`) used for **built-in PayPal** device-pay redirects.
    ///
    /// **Required** before PayPal device pay from a placement: the SDK always composes return/cancel as
    /// `\(scheme)://rokt-paypal-return` and `\(scheme)://rokt-paypal-cancel` (same idea as the Stripe payment extension’s fixed host pattern).
    /// Register **scheme** under `CFBundleURLTypes` / `CFBundleURLSchemes` in `Info.plist`, then forward matching URLs to ``handleURLCallback(with:)``.
    ///
    /// Pass `nil` to clear the stored scheme (PayPal device pay will fail until you set a valid scheme again).
    ///
    /// - Parameter scheme: Bare scheme string, or `nil` to clear.
    /// - Returns: `false` if a non-empty scheme is malformed or not declared in `Info.plist` when that check applies (skipped under XCTest and in **DEBUG** for known Rokt sample apps; see ``PayPalRedirectURLSchemeValidator/shouldValidateAgainstInfoPlist``).
    @discardableResult
    public static func setBuiltInPayPalRedirectURLScheme(_ scheme: String?) -> Bool {
        shared.roktImplementation.setBuiltInPayPalRedirectURLScheme(scheme)
    }

    /// Forward an incoming URL to built-in PayPal (when active) and registered payment extensions.
    ///
    /// Redirect-based payment methods (e.g. Afterpay, built-in PayPal) authenticate in a browser or
    /// web view and return to the host app via a custom URL scheme. The host app should forward every
    /// incoming URL to this method — the SDK handles built-in PayPal first, then asks each registered
    /// extension until one recognizes the URL.
    ///
    /// Example (SwiftUI):
    /// ```swift
    /// WindowGroup {
    ///     ContentView()
    ///         .onOpenURL { url in
    ///             Rokt.handleURLCallback(with: url)
    ///         }
    /// }
    /// ```
    ///
    /// - Parameter url: The URL received by the host app.
    /// - Returns: `true` if built-in PayPal or a registered payment extension handled the URL.
    @discardableResult
    public static func handleURLCallback(with url: URL) -> Bool {
        shared.roktImplementation.handleURLCallback(with: url)
    }

    /// Display a Shoppable Ads overlay placement.
    ///
    /// Always renders as an overlay/lightbox — no embedded views.
    /// Shows a loading indicator immediately while fetching the experience.
    /// Requires `registerPaymentExtension()` to be called first.
    ///
    /// - Parameters:
    ///   - identifier: The identifier for the view / page where you're displaying the placement
    ///   - attributes: User attributes for targeting
    ///   - config: Optional configuration (color mode, caching)
    ///   - onEvent: Callback for placement lifecycle and purchase events
    public static func selectShoppableAds(
        identifier: String,
        attributes: [String: String],
        config: RoktConfig? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil
    ) {
        shared.roktImplementation.selectShoppableAds(
            identifier: identifier,
            attributes: attributes,
            config: config,
            onRoktEvent: onEvent
        )
    }

    /// Currently by design the active Thank You page should always be the most recent Rokt layout.
    /// thus when closing the loop with purchaseFinalized, we can find the first state where instant purchase has been initiated and not closed.
    ///
    /// - Parameters:
    ///   - identifier: The identifier for the view / page where you're displaying the placement
    ///   - catalogItemId: It ID of the item being purchased
    ///   - success: Whether the purchase suceeded
    public static func purchaseFinalized(identifier: String, catalogItemId: String, success: Bool) {
        shared.roktImplementation.purchaseFinalized(identifier: identifier, catalogItemId: catalogItemId, success: success)
    }

    /// Set the session (id + token) to use for the next execute call.
    ///
    /// Use this when you have a session from a non-native integration (e.g. WebView)
    /// and want the session — including Bearer authorization for offers and events —
    /// to stay consistent across integrations. Call before the next execute.
    ///
    /// - Note: The SDK must be initialized. Empty `sessionId` or `sessionToken` values are ignored.
    /// - Note: ``RoktSession/expiresAt`` is optional (aligned with Web `sessionId` + `sessionToken`).
    ///   When omitted, a future JWT `exp` claim is used when present; otherwise (or when already past)
    ///   a short-lived default TTL is applied for local persistence. An expiry more than a year out is
    ///   capped locally, so ``getSession()`` may return an earlier value than was supplied.
    /// - Note: For the same `sessionId`, a cached JWT is retained unless the supplied JWT carries a
    ///   strictly later `exp` claim.
    ///
    /// - Parameter session: The session id and JWT session token to apply (optional expiry).
    public static func setSession(_ session: RoktSession) {
        shared.roktImplementation.setSession(session)
    }

    /// Get the current session (id + token) for use within a non-native integration e.g. WebView.
    ///
    /// - Returns: The session, or `nil` if the SDK is not initialized, no session is present, or the
    ///   persisted token has expired.
    public static func getSession() -> RoktSession? {
        shared.roktImplementation.getSession()
    }

    /// Set the session id to use for the next execute call.
    /// This is useful for cases where you have a session id from a non-native integration,
    /// e.g. WebView, and you want the session to be consistent across integrations.
    ///
    /// - Note: Empty strings are ignored and will not update the session.
    /// - Note: Prefer ``setSession(_:)`` so the session token is also applied for offers and events.
    ///
    /// - Parameters:
    ///   - sessionId: The session id to be set. Must be a non-empty string.
    @available(*, deprecated, message: "Use setSession(_:) to set session id and session token.")
    public static func setSessionId(sessionId: String) {
        RoktLogger.shared.warning(
            "Rokt.setSessionId(sessionId:) is deprecated. Use setSession(_:) to set session id and session token."
        )
        shared.roktImplementation.setSessionId(sessionId: sessionId)
    }

    /// Get the session id to use within a non-native integration e.g. WebView
    ///
    /// - Returns: The session id or nil if no session is present.
    /// - Note: Prefer ``getSession()`` to also read the session token.
    @available(*, deprecated, message: "Use getSession() to read session id and session token.")
    public static func getSessionId() -> String? {
        RoktLogger.shared.warning(
            "Rokt.getSessionId() is deprecated. Use getSession() to read session id and session token."
        )
        return shared.roktImplementation.getSessionId()
    }

    /// End the current Rokt session so the next `selectPlacements` call starts a new one.
    ///
    /// Intended for self-service terminals — kiosks, counter tablets, shared point-of-sale
    /// hardware — where a queue of unrelated customers uses a single device, and successive
    /// customers would otherwise be recorded as one person.
    ///
    /// Call this at a transaction boundary, not between screens within one customer's journey:
    /// two placements shown to the same customer are meant to share a session. Buffered events
    /// are flushed first, so the departing customer's events stay attributed to them. Safe to
    /// call when no session is active.
    ///
    /// - Note: This also clears the id returned by ``getSessionId()`` and the cached experience,
    ///   so a WebView session hand-off must be re-established afterwards.
    public static func clearSession() {
        shared.roktImplementation.clearSession()
    }

    /// Sets privacy flags for every placement request in this app session.
    ///
    /// Only the flags you set change: a flag left `nil` keeps the value from an earlier call, and
    /// `false` clears an earlier `true`. When the attributes of a placement call also carry a
    /// privacy flag, opt-out wins: the request opts out if either says `true`, so `false` here never
    /// undoes a `true` passed per call. The flags are kept in memory and can be set before
    /// ``initWith(roktTagId:)`` completes.
    ///
    /// This is for apps that use the Rokt SDK directly. If your app uses the mParticle SDK with the
    /// Rokt kit, set consent with the mParticle consent API instead: the kit does not see this call.
    ///
    /// ```swift
    /// Rokt.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
    /// ```
    ///
    /// ```objc
    /// [Rokt setPrivacyControl:[[RoktPrivacyControl alloc] initWithNoFunctional:nil
    ///                                                              noTargeting:@YES
    ///                                                         doNotShareOrSell:nil]];
    /// ```
    ///
    /// - Parameter privacyControl: The flags to change. `nil` flags keep their current value.
    public static func setPrivacyControl(_ privacyControl: RoktPrivacyControl) {
        shared.roktImplementation.setPrivacyControl(privacyControl)
    }

    /// Sets privacy flags for every placement request in this app session.
    ///
    /// Same as ``setPrivacyControl(_:)``: only the flags you pass change, `false` clears an earlier
    /// `true`, and opt-out wins against the privacy attributes of a placement call.
    ///
    /// ```swift
    /// Rokt.setPrivacyControl(noTargeting: true)
    /// ```
    ///
    /// - Parameters:
    ///   - noFunctional: `true` opts out of functional data usage, `nil` leaves it as is.
    ///   - noTargeting: `true` opts out of targeting, `nil` leaves it as is.
    ///   - doNotShareOrSell: `true` opts out of data sharing or sale, `nil` leaves it as is.
    public static func setPrivacyControl(
        noFunctional: Bool? = nil,
        noTargeting: Bool? = nil,
        doNotShareOrSell: Bool? = nil
    ) {
        setPrivacyControl(
            RoktPrivacyControl(
                noFunctional: noFunctional,
                noTargeting: noTargeting,
                doNotShareOrSell: doNotShareOrSell
            )
        )
    }
}
