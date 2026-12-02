import AppIntents
import AppKit
import NomadCore
import NomadUI
import SwiftUI

@main
struct NomadDashboardApp: App {
    @NSApplicationDelegateAdaptor(NomadAppDelegate.self) private var appDelegate
    // App-owned services outlive their windows. Each surface observes only the services it displays.
    private let settingsStore: AppSettingsStore
    private let snapshotStore: DashboardSnapshotStore
    private let locationStore: CurrentLocationStore
    private let launchAtLoginController: LaunchAtLoginController
    private let timeTrackingController: ProjectTimeTrackingController
    private let keepAwakeController: KeepAwakeController
    private let settingsNavigationController: SettingsNavigationController
    private let lifeController: NomadLifeController
    private let nomadsCurrentCity: NomadsCurrentCityController
    // Its initial location request can use NSApp, which SwiftUI creates after App.init.
    @StateObject private var runtimeCoordinator: NomadRuntimeCoordinator
    private let analytics: AppAnalytics
    private let nomadsCityProvider: NomadsCityProvider
    private let widgetSnapshotPublisher: WidgetSnapshotPublisher

    init() {
        let storageNamespace = AppRuntimeInfo.storageNamespace
        let settingsStore = AppSettingsStore(key: storageNamespace.settingsKey)
        let persistedSettings = settingsStore.settings
        let applicationSupportDirectory = (try? FileManager.default.nomadApplicationSupportDirectory(namespace: storageNamespace))
            ?? FileManager.default.temporaryDirectory.appendingPathComponent(
                storageNamespace.applicationSupportFolderName,
                isDirectory: true
            )
        let updateCoordinator: any UpdateCoordinator = if UpdateFeatureConfiguration.isEnabled {
            SparkleUpdateCoordinator(automaticChecksEnabled: persistedSettings.automaticUpdateChecksEnabled)
        } else {
            PausedUpdateCoordinator()
        }

        let dependencies = DashboardDependencies.live(
            applicationSupportDirectory: applicationSupportDirectory,
            latencyHosts: persistedSettings.latencyHosts,
            historyRetentionHours: persistedSettings.historyRetentionHours,
            reliefWebAppName: reliefWebAppName(),
            hudUserAPIToken: AppRuntimeConfiguration.resolveHUDUserAPIToken(
                userSetting: persistedSettings.hudUserAPIToken
            ),
            tankerkonigAPIKey: AppRuntimeConfiguration.resolveTankerkonigAPIKey(
                userSetting: persistedSettings.tankerkonigAPIKey
            ),
            smartravellerBrowserFetcher: WebKitSmartravellerBrowserFetcher(),
            updateCoordinator: updateCoordinator
        )
        let launchAtLoginController = LaunchAtLoginController(initialEnabled: persistedSettings.launchAtLoginEnabled)
        let timeTrackingController = ProjectTimeTrackingController(
            settingsStore: settingsStore,
            ledgerStore: FileTimeTrackingLedgerStore(
                fileURL: applicationSupportDirectory.appendingPathComponent("time-tracking-ledger.json")
            )
        )
        let keepAwakeController = KeepAwakeController(settingsStore: settingsStore, lidClosed: PowerHelperClient())
        let analyticsContext = AnalyticsContext(
            appID: AppRuntimeInfo.telemetryDeckAppID,
            appName: AppRuntimeInfo.appName,
            appVersion: AppRuntimeInfo.marketingVersion,
            buildNumber: AppRuntimeInfo.buildNumber,
            distributionChannel: AppRuntimeInfo.analyticsDistributionChannel,
            appType: .menuBar
        )
        let analytics = AppAnalytics(
            client: AnalyticsClientFactory.makeClient(context: analyticsContext),
            keyPrefix: "\(AppRuntimeInfo.bundleIdentifier).Analytics"
        )

        if settingsStore.settings.launchAtLoginEnabled != launchAtLoginController.isEnabled {
            settingsStore.settings.launchAtLoginEnabled = launchAtLoginController.isEnabled
        }

        let snapshotStore = DashboardSnapshotStore(settingsStore: settingsStore, dependencies: dependencies, analytics: analytics)
        // Siri and Shortcuts intents read these live stores, and the widgets are fed from them.
        AppDependencyManager.shared.add(dependency: snapshotStore)
        AppDependencyManager.shared.add(dependency: settingsStore)
        IntentSnapshotReader.registerLaunch()
        widgetSnapshotPublisher = WidgetSnapshotPublisher(snapshotStore: snapshotStore, settingsStore: settingsStore)
        let nomadsCityProvider = NomadsCityProvider()
        self.nomadsCityProvider = nomadsCityProvider
        let nomadsCurrentCity = NomadsCurrentCityController(
            provider: nomadsCityProvider,
            storageURL: applicationSupportDirectory.appendingPathComponent("nomads-current-city.json"),
            preferencesKey: "\(storageNamespace.settingsKey).NomadsCurrentCity"
        )
        self.nomadsCurrentCity = nomadsCurrentCity
        let locationStore = CurrentLocationStore()
        let lifeController = NomadLifeController(storageURL: applicationSupportDirectory.appendingPathComponent("workplace-diary.json"), preferencesKey: "\(storageNamespace.settingsKey).NomadLife")
        self.settingsStore = settingsStore
        self.snapshotStore = snapshotStore
        self.locationStore = locationStore
        self.lifeController = lifeController
        _runtimeCoordinator = StateObject(wrappedValue: NomadRuntimeCoordinator(
            snapshotStore: snapshotStore,
            locationStore: locationStore,
            settingsStore: settingsStore,
            timeTracking: timeTrackingController,
            keepAwake: keepAwakeController,
            life: lifeController,
            nomadsCurrentCity: nomadsCurrentCity
        ))
        self.launchAtLoginController = launchAtLoginController
        self.timeTrackingController = timeTrackingController
        self.keepAwakeController = keepAwakeController
        settingsNavigationController = SettingsNavigationController()
        self.analytics = analytics
        analytics.recordAppLaunch()
    }

    /// Links from the widgets (`nomaddashboard://dashboard`) are handled by `NomadAppDelegate`; no window scene
    /// may claim them, or SwiftUI opens that window instead.
    var body: some Scene {
        MenuBarExtra {
            DashboardWindowSurface(runtimeCoordinator: runtimeCoordinator) {
                DashboardRootView(
                    lifeController: lifeController,
                    nomadsCurrentCity: nomadsCurrentCity,
                    runtimeCoordinator: runtimeCoordinator,
                    snapshotStore: snapshotStore,
                    settingsStore: settingsStore,
                    locationStore: locationStore,
                    timeTrackingController: timeTrackingController,
                    keepAwakeController: keepAwakeController,
                    settingsNavigationController: settingsNavigationController,
                    updatesEnabled: UpdateFeatureConfiguration.isEnabled
                )
            }
            .task {
                if settingsStore.settings.usesDeviceLocation || lifeController.preferences.isAutomaticCollectionEnabled {
                    locationStore.prepareForWeather()
                }
            }
            .onAppear {
                analytics.recordPrimaryUIOpened(analyticsEnabled: settingsStore.settings.shareAnonymousAnalytics)
            }
            .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        } label: {
            MenuBarStatusLabel(
                snapshotStore: snapshotStore,
                settingsStore: settingsStore,
                keepAwakeController: keepAwakeController
            )
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit \(AppRuntimeInfo.appName)") { runtimeCoordinator.quitApplication() }
                    .keyboardShortcut("q", modifiers: [.command])
            }
            if AppRuntimeInfo.isDebugBuild {
                CommandGroup(replacing: .saveItem) {
                    Button("Save Screenshot") {
                        DebugScreenshotService.shared.saveFrontmostVisibleWindowScreenshot()
                    }
                    .keyboardShortcut("s", modifiers: [.command])
                }
            }
        }

        Window("Settings", id: "settings") {
            SettingsView(
                settingsStore: settingsStore,
                snapshotStore: snapshotStore,
                locationStore: locationStore,
                launchAtLoginController: launchAtLoginController,
                timeTrackingController: timeTrackingController,
                lifeController: lifeController,
                notifications: runtimeCoordinator.notifications,
                settingsNavigationController: settingsNavigationController,
                updatesEnabled: UpdateFeatureConfiguration.isEnabled,
                analytics: analytics
            )
            .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 780, height: 600)
        .handlesExternalEvents(matching: [])

        Window("About Nomad Dashboard", id: "about") {
            AboutView()
                .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])

        Window("Visited Map", id: "visited-map") {
            VisitedMapWindowView(
                snapshotStore: snapshotStore,
                settingsStore: settingsStore,
                settingsNavigationController: settingsNavigationController
            )
            .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .handlesExternalEvents(matching: [])

        Window("Workplace Diary", id: "workplace-diary") {
            WorkplaceDiaryWindow(controller: lifeController, locationStore: locationStore)
                .frame(minWidth: 620, minHeight: 470)
                .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .defaultSize(width: 740, height: 600)
        .handlesExternalEvents(matching: [])

        Window("Explore Cities", id: "explore-cities") {
            NomadsCityExplorerView(provider: nomadsCityProvider, currentCity: nomadsCurrentCity)
                .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .defaultSize(width: 1_100, height: 760)
        .handlesExternalEvents(matching: [])

        Window("Trip Planner", id: "trip-planner") {
            TripPlannerWindowContent(
                settingsStore: settingsStore,
                snapshotStore: snapshotStore,
                lifeController: lifeController
            )
            .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .defaultSize(width: 900, height: 640)
        .handlesExternalEvents(matching: [])

        Window("Time Tracking", id: "time-tracking") {
            TimeTrackingWindowView(
                settingsStore: settingsStore,
                controller: timeTrackingController
            )
            .background(WindowVisibilityObserver { visibility in
                runtimeCoordinator.setVisible(visibility == .visible, surface: "time-tracking")
            })
            .modifier(SceneAppearanceSync(settingsStore: settingsStore))
        }
        .handlesExternalEvents(matching: [])
    }
}

private struct TripPlannerWindowContent: View {
    let settingsStore: AppSettingsStore
    let snapshotStore: DashboardSnapshotStore
    @ObservedObject var lifeController: NomadLifeController

    var body: some View {
        TripPlannerView(
            settingsStore: settingsStore,
            snapshotStore: snapshotStore,
            homeTimeZoneIdentifier: lifeController.preferences.homeTimeZoneIdentifier,
            openURLAction: ExternalActions.openWebURL,
            copyTextAction: ExternalActions.copyText
        )
    }
}

private func reliefWebAppName() -> String? {
    if let environmentValue = ProcessInfo.processInfo.environment["RELIEFWEB_APPNAME"]?
        .trimmingCharacters(in: .whitespacesAndNewlines), environmentValue.isEmpty == false
    {
        return environmentValue
    }

    if let plistValue = Bundle.main.object(forInfoDictionaryKey: "ReliefWebAppName") as? String {
        let trimmedValue = plistValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedValue.isEmpty == false {
            return trimmedValue
        }
    }

    return Bundle.main.bundleIdentifier
}

private struct SceneAppearanceSync: ViewModifier {
    @ObservedObject var settingsStore: AppSettingsStore

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(settingsStore.settings.appearanceMode.preferredColorScheme)
            .overlay {
                // Keep window chrome on the macOS system appearance. Only the scene content
                // gets the app-selected appearance override so MenuBarExtra/titlebar controls
                // continue rendering with the native toolbar theme.
                ContentAppearanceBridge(appearance: settingsStore.settings.appearanceMode.appKitAppearance)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
    }
}
