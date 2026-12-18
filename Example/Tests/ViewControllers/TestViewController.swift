import UIKit
@testable import Rokt_Widget

class TestViewController: UIViewController {

    var displayedOnce = false
    var closingCallbackCalled = false
    var onShouldShowCallbackCalled = false
    var onShouldHideCallbackCalled = false
    var hideLocation1 = false
    var attachLocation1 = true
    var cutOffParentSize: CGSize?
    var pageInitAttr: String?
    var embeddedLocation1, embeddedLocation2, embeddedLocation4: RoktEmbeddedView!
    private(set) var didStartSDKExecution = false

    override func viewDidLoad() {
        intitialSDK()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        executeSDK()
    }

    fileprivate func intitialSDK() {
        Rokt.initWith(roktTagId: "test_tag_id")
    }

    fileprivate func executeSDK() {
        guard !didStartSDKExecution else { return }
        didStartSDKExecution = true
        attachEmbeddedLocations()
        let placements: [String: RoktEmbeddedView] = ["Location1": embeddedLocation1,
                                                      "Location2": embeddedLocation2,
                                                      "Location4": embeddedLocation4]

        // Testing showing in viewDidAppear to avoid "view is not in the window hierarchy" error when running tests
        // Showing works correctly in viewDidLoad in normal execution

        if !displayedOnce {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                var attributes = ["email": "jenny123123@rokt.com",
                                  "firstname": "jenny",
                                  "lastname": "anonymous",
                                  "mobile": "0444444444",
                                  "postcode": "2000"]

                if let pageInitAttr = self.pageInitAttr {
                    attributes[RoktAPIHelper.attributesPageInitKey] = pageInitAttr
                }

                Rokt.selectPlacements(
                    identifier: "Test",
                    attributes: attributes,
                    placements: placements,
                    onEvent: { roktEvent in
                        if roktEvent is RoktEvent.ShowLoadingIndicator {
                            self.onShouldShowCallbackCalled = true
                        } else if roktEvent is RoktEvent.HideLoadingIndicator {
                            self.onShouldHideCallbackCalled = true
                        } else if roktEvent is RoktEvent.PlacementClosed {
                            self.closingCallbackCalled = true
                        } else if roktEvent is RoktEvent.PlacementInteractive {
                            if !self.attachLocation1 {
                                self.view.addSubview(self.embeddedLocation1)
                            }
                            self.displayedOnce = true
                        }
                    }
                )
            }
        }
    }

    fileprivate func attachEmbeddedLocations() {

        if let cutOffParentSize = self.cutOffParentSize {
            let cutOffFrame = CGRect(origin: self.view.frame.origin, size: cutOffParentSize)
            self.view.frame = cutOffFrame
        }

        embeddedLocation1 = RoktEmbeddedView(frame: CGRect(x: 0, y: 50, width: self.view.frame.width, height: 0))
        embeddedLocation2 = RoktEmbeddedView(frame: CGRect(x: 0, y: 200, width: self.view.frame.width, height: 0))
        embeddedLocation4 = RoktEmbeddedView(frame: CGRect(x: 0, y: 200, width: self.view.frame.width, height: 0))
        if self.attachLocation1 {
            self.view.addSubview(embeddedLocation1)
        }
        self.view.addSubview(embeddedLocation2)
        self.view.addSubview(embeddedLocation4)

        if self.hideLocation1 {
            embeddedLocation1.isHidden = true
        }
    }

}

extension TestViewController {
    func installInTestWindow() {
        guard let window = UIApplication.shared.roktTestWindow else { return }
        window.rootViewController = self
        window.makeKeyAndVisible()
        loadViewIfNeeded()
        executeSDK()
    }
}

extension UIViewController {
    static func clearTestWindowRoot() {
        UIApplication.shared.roktTestWindow?.rootViewController = nil
    }

    /// Waits for any in-flight overlay presentation and dismissal on this presenter to settle
    /// before releasing the presenter or clearing the shared test window root.
    func waitForPresentedOverlayDismissal(
        expectingPresentation: Bool = false,
        timeout: TimeInterval = 5.0
    ) {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var handledPresentation = false

        while ProcessInfo.processInfo.systemUptime < deadline {
            if hasActivePresentationTransition() {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                if presentedViewController == nil && !hasActivePresentationTransition() {
                    handledPresentation = true
                }
                continue
            }

            if presentedViewController != nil {
                var dismissed = false
                dismiss(animated: false) {
                    dismissed = true
                }
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if dismissed && presentedViewController == nil && !hasActivePresentationTransition() {
                        break
                    }
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                }
                handledPresentation = true
                continue
            }

            if expectingPresentation && !handledPresentation {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                continue
            }

            return
        }
    }

    private func hasActivePresentationTransition() -> Bool {
        var current: UIViewController? = self
        while let controller = current {
            if controller.isBeingPresented
                || controller.isBeingDismissed
                || controller.transitionCoordinator != nil {
                return true
            }
            current = controller.presentedViewController
        }
        return false
    }
}

private extension UIApplication {
    var roktTestWindow: UIWindow? {
        let windows = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
}
