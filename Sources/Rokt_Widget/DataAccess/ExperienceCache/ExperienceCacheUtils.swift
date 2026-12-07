import Foundation
internal import RoktUXHelper

struct ExperienceCacheUtils {

    struct ExperienceResponseFileData: Codable {
        let experienceResponse: String
        let cachedTime: Date
        /// Identifies this cached response. Its view state files carry it in their names, so state
        /// can only ever be restored into, or merged with, the response that produced it.
        let generation: String
    }

    struct PluginViewStateFileData: Codable {
        let offerIndex: Int?
        let isPluginDismissed: Bool?
        let customStateMap: RoktUXCustomStateMap?
    }

    private static let experienceResponseFilePrefix = "RoktExperienceResponseV3"
    private static let viewStateFilePrefix = "RoktPluginViewState"
    private static let experiencesViewStateFilePrefix = "RoktExperiencesViewState"

    private static let experienceResponseJsonKey = "experienceResponse"
    private static let cacheExpiryJsonKey = "cacheExpiry"

    // MARK: Experience response

    /**
     Compute and return experience response full file name

     - Parameters:
      - viewName: A string representing the targetted view name received in execute.
      - attributes: A string dictionary containing the custom attributes received in execute.
     */
    static func getExperienceResponseCacheFileName(viewName: String?,
                                                   attributes: [String: String]) -> String {
        let hashKey = getExperienceCacheHashKey(viewName: viewName, attributes: attributes)
        return String(format: "%@%@", experienceResponseFilePrefix, hashKey)
    }

    /**
     Whether a cache file belongs to the given response generation, and so must survive the eviction
     that runs when that response is cached.

     - Parameters:
      - fileName: The last path component of a file in the experience cache directory.
      - generation: The generation of the response being cached.
     */
    static func isFileName(_ fileName: String, ofGeneration generation: String) -> Bool {
        fileName.contains(generation)
    }

    /**
     Generate and return full contents to be written to experience response cache file. This consists of the experience response, cache expiry and generation.

     - Parameters:
      - experienceResponse: A string of the entire experience response.
      - generation: A new identifier for this response, shared with the view state it produces.
     */
    static func generateExperienceResponseCacheFileContent(experienceResponse: String,
                                                           generation: String) -> ExperienceResponseFileData? {
        return ExperienceResponseFileData(experienceResponse: experienceResponse,
                                          cachedTime: RoktSDKDateHandler.currentDate(),
                                          generation: generation)
    }

    /**
     Get the cached experience response and its generation from raw, existing experience response cache file content if file contents are in the correct format and cache is not expired.

     - Parameters:
      - fileContent: [String]? Undecoded raw file content
     */
    static func getValidExperienceResponse(data: Data, cacheDuration: TimeInterval) -> ExperienceResponseFileData? {
        do {
            let decodedData = try JSONDecoder().decode(ExperienceResponseFileData.self, from: data)
            if RoktSDKDateHandler.currentDate() < decodedData.cachedTime.advanced(by: cacheDuration) {
                return decodedData
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: Plugin view state

    /**
     Generate and return full contents to be written to plugin view state cache file.

     - Parameters:
      - pluginViewState: RoktPluginViewState object storing latest view state for a plugin, to be written to file
     */
    static func generatePluginViewStateCacheFileContent(pluginViewState: RoktPluginViewState) -> PluginViewStateFileData {
        return PluginViewStateFileData(offerIndex: pluginViewState.offerIndex,
                                       isPluginDismissed: pluginViewState.isPluginDismissed,
                                       customStateMap: pluginViewState.customStateMap)
    }

    /**
     Get plugin view state from raw, existing plugin view state cache file content if file contents are in the correct format

     - Parameters:
      - data: Undecoded raw file content of type Data
     */
    static func getValidPluginViewState(pluginId: String, data: Data) -> RoktPluginViewState? {
        do {
            let decodedData = try JSONDecoder().decode(PluginViewStateFileData.self, from: data)
            return RoktPluginViewState(
                pluginId: pluginId,
                offerIndex: decodedData.offerIndex,
                isPluginDismissed: decodedData.isPluginDismissed,
                customStateMap: decodedData.customStateMap
            )
        } catch {
            return nil
        }
    }

    /**
     Compute and return plugin view state full file name

     - Parameters:
      - pluginId: A string representing the plugin ID. It is hashed so the file name never carries raw identifier bytes.
      - viewName: A string representing the targetted view name received in execute.
      - attributes: A string dictionary containing the custom attributes received in execute.
      - generation: The generation of the cached response this view state belongs to.
     */
    static func getPluginViewStateFileName(pluginId: String,
                                           viewName: String?,
                                           attributes: [String: String],
                                           generation: String) -> String {
        let hashKey = getExperienceCacheHashKey(viewName: viewName, attributes: attributes)
        return String(format: "%@%@%@%@", viewStateFilePrefix, hashKey, generation, pluginId.sha256())
    }

    // MARK: Experiences view state

    /**
     Compute and return experiences view state full file name

     - Parameters:
      - viewName: A string representing the targetted view name received in execute.
      - attributes: A string dictionary containing the custom attributes received in execute.
      - generation: The generation of the cached response this view state belongs to.
     */
    static func getExperiencesViewStateFileName(viewName: String?,
                                                attributes: [String: String],
                                                generation: String) -> String {
        let hashKey = getExperienceCacheHashKey(viewName: viewName, attributes: attributes)
        return String(format: "%@%@%@", experiencesViewStateFilePrefix, hashKey, generation)
    }

    /**
     Generate and return full contents to be written to experiences view state cache file.

     - Parameters:
      - experiencesViewState: ExperiencesViewState object, storing latest view state for the experience, to be written to file
     */
    static func generateExperiencesViewStateCacheFileContent(
        experiencesViewState: ExperiencesViewState
    ) -> ExperiencesViewState? {
        return ExperiencesViewState(sentEventHashes: experiencesViewState.sentEventHashes)
    }

    /**
     Get experience response from raw, existing experience view state cache file content if file contents are in the correct format.

     - Parameters:
      - data: [String]? Undecoded raw file content
     */
    static func getValidExperiencesViewState(data: Data) -> ExperiencesViewState? {
        do {
            let decodedData = try JSONDecoder().decode(ExperiencesViewState.self, from: data)
            return ExperiencesViewState(sentEventHashes: decodedData.sentEventHashes)
        } catch {
            return nil
        }
    }

    // MARK: Per-call purchase attributes

    /// Normalised keys whose values describe the purchase being made in this call. They are always part
    /// of the cache key, so a response cached for one purchase is never served to a call for another.
    private static let perCallPurchaseAttributeKeys: Set<String> = [
        "paymenttype", "rawpaymenttype", "paymentmethod", "ccbin", "rawccbin", "creditcardbin",
        "paymentbinfirst6", "cardtype", "last4", "last4digits", "paypalpayerid", "confirmationref",
        "confirmationnum", "confirmationnumber", "orderid", "ordernumber", "transactionid", "amount",
        "totalprice", "subtotal", "tax", "totaltax", "shipping", "totalshipping", "discount", "currency",
        "cartitems", "quantity", "conversiontype"
    ]
    private static let perCallPurchaseAttributeKeyPrefixes = ["paymentserviceprovider"]

    /**
     Whether an attribute key describes the purchase being made in this call, such as a payment type or
     an order reference.

     Keys are compared lowercased with every character other than a-z, 0-9 and `.` removed, so
     `paymentType`, `payment_type` and `Payment-Type` all count. For a namespaced key such as
     `rokt.ccbin`, the part after the last `.` is compared.

     - Parameters:
      - key: An attribute key received in execute.
     */
    static func isPerCallPurchaseAttributeKey(_ key: String) -> Bool {
        let normalised = normalisedAttributeKey(key)
        let lastSegment = normalised.split(separator: ".").last.map(String.init) ?? ""
        return [normalised, lastSegment].contains { candidate in
            perCallPurchaseAttributeKeys.contains(candidate)
                || perCallPurchaseAttributeKeyPrefixes.contains { candidate.hasPrefix($0) }
        }
    }

    private static func normalisedAttributeKey(_ key: String) -> String {
        String(key.lowercased().unicodeScalars.filter { scalar in
            ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "."
        }.map(Character.init))
    }

    /**
     Compute and return experience cache hash key

     - Parameters:
      - viewName: A string representing the targetted view name received in execute.
      - attributes: A string dictionary containing the custom attributes received in execute.
     */
    private static func getExperienceCacheHashKey(viewName: String?,
                                                  attributes: [String: String]) -> String {
        let attributesString = attributes.sorted(by: { $0.0 < $1.0 }).map { "\($0):\($1)" }.joined(separator: "")
        return (viewName ?? "").appending(attributesString).sha256()
    }
}
