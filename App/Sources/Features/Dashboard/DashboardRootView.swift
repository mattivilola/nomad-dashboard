import AppKit
import Combine
import CoreLocation
import NomadCore
import NomadUI
import SwiftUI

struct DashboardWindowSurface<Content: View>: View {
    let runtimeCoordinator: NomadRuntimeCoordinator
    @ViewBuilder let content: () -> Content
    @State private var visibility = WindowVisibility.hidden

    var body: some View {
        Group {
            if visibility != .hidden {
                content()
                    .environment(\.nomadInterfaceActive, visibility == .visible)
            } else {
                Color.clear
            }
        }
        .frame(width: DashboardPanelView.panelSize.width, height: DashboardPanelView.panelSize.height)
        .background(WindowVisibilityObserver { visibility in
            self.visibility = visibility
            runtimeCoordinator.setVisible(visibility == .visible, surface: "dashboard")
        })
    }
}

struct DashboardRootView: View {
    @ObservedObject var lifeController: NomadLifeController
    let nomadsCurrentCity: NomadsCurrentCityController
    let runtimeCoordinator: NomadRuntimeCoordinator
    @State private var showsOfflineEssentials = false
    @ObservedObject var snapshotStore: DashboardSnapshotStore
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var locationStore: CurrentLocationStore
    @ObservedObject var timeTrackingController: ProjectTimeTrackingController
    @ObservedObject var keepAwakeController: KeepAwakeController
    let settingsNavigationController: SettingsNavigationController
    let updatesEnabled: Bool

    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedFuelStation: FuelStationMapDestination?
    @State private var selectedEmergencyHospital: EmergencyHospitalMapDestination?
    @State private var selectedTravelAlertKind: TravelAlertKind?
    @State private var locationRefreshTask: Task<Void, Never>?
    @State private var pendingLocationRefresh: CLLocation?
    @State private var lastLocationRefreshLocation: CLLocation?
    /// An arrival briefing the user asked for from the header menu, kept until they dismiss it.
    @State private var reopenedArrival: ArrivalEvent?

    var body: some View {
        DashboardPanelView(
            snapshot: snapshotStore.snapshot,
            overviewContent: AnyView(VStack(spacing: 10) {
                NomadWorkReadinessView(
                    snapshot: snapshotStore.snapshot,
                    policy: snapshotStore.resourcePolicy,
                    homeTimeZoneIdentifier: lifeController.preferences.homeTimeZoneIdentifier,
                    dataUsageMode: settingsStore.settings.dataUsageMode,
                    travelProfile: settingsStore.settings.travelProfile,
                    weatherAvailabilityExplanation: AppRuntimeInfo.weatherAvailabilityExplanation,
                    settings: settingsStore.settings,
                    visitedCountryDays: snapshotStore.visitedCountryDays,
                    timeZoneShifts: snapshotStore.timeZoneShifts,
                    reopenedArrival: reopenedArrival,
                    changeDataUsage: { [settingsStore] mode in
                        Task { @MainActor in
                            settingsStore.settings.dataUsageMode = mode
                        }
                    },
                    openDiary: { openDashboardWindow(.workplaceDiary) },
                    openPreferences: openHomeTimeZoneSettings,
                    openOfflineEssentials: { showsOfflineEssentials = true },
                    openExploreCities: { openDashboardWindow(.exploreCities) },
                    openTripPlanner: openTripPlanner,
                    acknowledgeArrival: acknowledgeArrivalBriefing,
                    startDataGuardMonitoring: { snapshotStore.setManualMeteredSessionEnabled(true) }
                )
                NomadsCurrentCitySummaryView(controller: nomadsCurrentCity) {
                    openDashboardWindow(.exploreCities)
                }
            }),
            sectionActivity: snapshotStore.sectionActivity,
            resourcePolicy: snapshotStore.resourcePolicy,
            retrySection: { section in Task { await snapshotStore.refresh(section: section) } },
            refreshActivity: snapshotStore.refreshActivity,
            settings: settingsStore.settings,
            dashboardCardOrder: settingsStore.settings.dashboardCardOrder,
            dashboardCardWidthModes: settingsStore.settings.dashboardCardWidthModes,
            dashboardCollapsedCards: settingsStore.settings.dashboardCollapsedCards,
            travelProfile: settingsStore.settings.travelProfile,
            isPublicIPLocationEnabled: settingsStore.settings.publicIPGeolocationEnabled,
            travelAlertPreferences: settingsStore.settings.travelAlertPreferences,
            visitedCountryDays: snapshotStore.visitedCountryDays,
            versionDescription: AppRuntimeInfo.versionDescription,
            buildFlavorBadgeTitle: AppRuntimeInfo.headerFlavorBadgeTitle,
            weatherAvailabilityExplanation: AppRuntimeInfo.weatherAvailabilityExplanation,
            locationStatusDetail: locationStore.diagnostics.detailText,
            appIcon: AppRuntimeInfo.applicationIconImage,
            timeTrackingDashboardState: timeTrackingController.dashboardState,
            refreshAction: refresh,
            toggleAppearanceAction: toggleAppearance,
            playTimeTrackingAction: { Task { await timeTrackingController.play() } },
            pauseTimeTrackingAction: { Task { await timeTrackingController.pause() } },
            resumeTimeTrackingAction: { Task { await timeTrackingController.resume() } },
            stopTimeTrackingAction: { Task { await timeTrackingController.stop() } },
            reportTimeTrackingInterruptionAction: { Task { await timeTrackingController.reportInterruption() } },
            allocateTimeTrackingAction: { bucket in
                Task {
                    await timeTrackingController.allocateCurrentDayPending(to: bucket)
                }
            },
            openTimeTrackingAction: openTimeTracking,
            openTripPlannerAction: openTripPlanner,
            keepAwakeSession: keepAwakeController.session,
            keepAwakeKeepsDisplayOn: settingsStore.settings.keepAwakeKeepsDisplayOn,
            startKeepAwakeAction: { keepAwakeController.start($0) },
            stopKeepAwakeAction: { keepAwakeController.stop() },
            setKeepAwakeKeepsDisplayOnAction: { keepAwakeController.setKeepsDisplayOn($0) },
            keepAwakeWhileLidClosed: settingsStore.settings.keepAwakeWhileLidClosed,
            keepAwakeLidClosedState: keepAwakeController.lidClosedState,
            keepAwakeEndReason: keepAwakeController.lastEndReason,
            keepAwakeErrorMessage: keepAwakeController.lastErrorMessage,
            setKeepAwakeWhileLidClosedAction: { keepAwakeController.setKeepsAwakeWhileLidClosed($0) },
            allowKeepAwakeLidClosedAction: { keepAwakeController.openLidClosedApprovalSettings() },
            copyIPAddressAction: copyIPAddress,
            openVisitedMapAction: openVisitedMap,
            showArrivalBriefingAction: showArrivalBriefing,
            openNetworkSettingsAction: openNetworkSettings,
            openFuelStationMapPreviewAction: openFuelStationMapPreview,
            openFuelStationInGoogleMapsAction: openFuelStationInGoogleMaps,
            openEmergencyHospitalMapPreviewAction: openEmergencyHospitalMapPreview,
            openEmergencyHospitalInGoogleMapsAction: openEmergencyHospitalInGoogleMaps,
            openTravelAlertSourceAction: openTravelAlertSource,
            openTravelAlertDetailAction: { selectedTravelAlertKind = $0 },
            openExternalURLAction: openExternalURL,
            copyTextAction: copyText,
            checkForUpdatesAction: checkForUpdatesAction,
            openSettingsAction: openSettings,
            openSettingsForCard: openSettings(for:),
            openSurfSpotSettingsAction: openSurfSpotSettings,
            openAboutAction: openAbout,
            quitAction: quitApplication,
            onCardOrderChange: persistDashboardCardOrder,
            onCardWidthModesChange: persistDashboardCardWidthModes,
            onCollapsedCardsChange: persistDashboardCollapsedCards,
            onTravelProfileChange: { settingsStore.settings.applyTravelProfile($0) },
            onWeatherForecastExpandedChange: persistWeatherForecastExpanded,
            setManualMeteredSessionEnabled: { snapshotStore.setManualMeteredSessionEnabled($0) },
            markCurrentNetworkAsMetered: { snapshotStore.markCurrentNetworkAsMetered() },
            forgetCurrentMeteredNetwork: { snapshotStore.forgetCurrentMeteredNetwork() },
            resetMeteredUsagePeriod: { Task { await snapshotStore.resetMeteredUsagePeriod() } },
            requestLocationForWiFiNamesAction: handleWiFiSSIDLocationAccess,
            wifiSSIDLocationButtonTitle: wifiSSIDLocationButtonTitle
        )
        .sheet(isPresented: $showsOfflineEssentials) { OfflineEssentialsView(store: snapshotStore, settings: settingsStore.settings) }
        .sheet(item: $selectedFuelStation) { station in
            FuelStationPreviewSheet(
                station: station,
                openInGoogleMapsAction: { openFuelStationInGoogleMaps(station) }
            )
        }
        .sheet(item: $selectedEmergencyHospital) { hospital in
            EmergencyHospitalPreviewSheet(
                hospital: hospital,
                openInGoogleMapsAction: { openEmergencyHospitalInGoogleMaps(hospital) }
            )
        }
        .sheet(item: $selectedTravelAlertKind) { kind in
            // Derived from the live snapshot so the open sheet follows refreshes.
            if let state = snapshotStore.snapshot.travelAlerts?.state(for: kind) {
                TravelAlertDetailSheet(
                    presentation: TravelAlertDetailPresentation(state: state),
                    openURLAction: openTravelAlertSource
                )
            }
        }
        .onChange(of: selectedTravelAlertState == nil) { _, isMissing in
            if isMissing {
                selectedTravelAlertKind = nil
            }
        }
        .onDisappear {
            locationRefreshTask?.cancel()
        }
    }

    private var selectedTravelAlertState: TravelAlertSignalState? {
        selectedTravelAlertKind.flatMap { snapshotStore.snapshot.travelAlerts?.state(for: $0) }
    }

    private func refresh() {
        if settingsStore.settings.usesDeviceLocation {
            locationStore.requestCurrentLocation()
        }

        Task {
            await snapshotStore.refresh(manual: true)
        }
    }

    private func toggleAppearance() {
        settingsStore.settings.appearanceMode = settingsStore.settings.appearanceMode
            .toggled(resolvedSystemAppearanceIsDark: colorScheme == .dark)
    }

    private func copyIPAddress() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snapshotStore.snapshot.travelContext.publicIP?.address ?? "", forType: .string)
    }

    private func copyText(_ text: String) {
        ExternalActions.copyText(text)
    }

    private func openExternalURL(_ url: URL) {
        ExternalActions.openWebURL(url)
    }

    private func openNetworkSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private func handleWiFiSSIDLocationAccess() {
        locationStore.requestWiFiSSIDAccess()
        Task { await snapshotStore.refresh() }
    }

    private var wifiSSIDLocationButtonTitle: String {
        if locationStore.diagnostics.isLocationServicesEnabled == false {
            return "Open Location Services…"
        }
        return switch locationStore.authorizationStatus {
        case .notDetermined:
            "Allow location for Wi‑Fi names…"
        case .denied, .restricted:
            "Open Location Settings…"
        case .authorizedAlways, .authorizedWhenInUse:
            "Refresh location for Wi‑Fi names…"
        @unknown default:
            "Open Location Settings…"
        }
    }

    private func openSettings() {
        openDashboardWindow(.settings)
    }

    /// Opens Settings on the group that controls `card`'s feature, or plainly when the card has no setting of its own.
    private func openSettings(for card: DashboardCardID) {
        if let target = card.settingsFocusTarget {
            settingsNavigationController.focus(target)
        }

        openDashboardWindow(.settings)
    }

    private func openAbout() {
        openDashboardWindow(.about)
    }

    private func openSurfSpotSettings() {
        settingsNavigationController.focus(.surfSpot)
        openDashboardWindow(.settings)
    }

    private func openHomeTimeZoneSettings() {
        settingsNavigationController.focus(.homeTimeZone)
        openDashboardWindow(.settings)
    }

    /// Re-opens the briefing for the current country, also after it was acknowledged.
    private func showArrivalBriefing() {
        reopenedArrival = ArrivalBriefingEvents.reopened(
            countryDays: snapshotStore.visitedCountryDays,
            currentCountryCode: snapshotStore.snapshot.currentCountryCode,
            now: .now,
            calendar: .current
        )
    }

    private func acknowledgeArrivalBriefing(countryCode: String) {
        reopenedArrival = nil
        settingsStore.settings = ArrivalBriefing.acknowledged(
            settings: settingsStore.settings,
            countryCode: countryCode,
            now: .now
        )
    }

    private func openVisitedMap() {
        openDashboardWindow(.visitedMap)
    }

    private func openTimeTracking() {
        openDashboardWindow(.timeTracking)
    }

    private func openTripPlanner() {
        openDashboardWindow(.tripPlanner)
    }

    private func openFuelStationMapPreview(_ station: FuelStationMapDestination) {
        guard station.isCoordinateValid else {
            return
        }

        selectedFuelStation = station
    }

    private func openFuelStationInGoogleMaps(_ station: FuelStationMapDestination) {
        guard let url = station.googleMapsURL else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private func openEmergencyHospitalMapPreview(_ hospital: EmergencyHospitalMapDestination) {
        guard hospital.isCoordinateValid else {
            return
        }

        selectedEmergencyHospital = hospital
    }

    private func openEmergencyHospitalInGoogleMaps(_ hospital: EmergencyHospitalMapDestination) {
        guard let url = hospital.googleMapsURL else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private func openTravelAlertSource(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private func quitApplication() {
        runtimeCoordinator.quitApplication()
    }

    private func persistDashboardCardOrder(_ cardOrder: [DashboardCardID]) {
        let sanitizedOrder = DashboardCardID.sanitizedOrder(cardOrder)
        guard settingsStore.settings.dashboardCardOrder != sanitizedOrder else {
            return
        }

        settingsStore.settings.dashboardCardOrder = sanitizedOrder
    }

    private func persistDashboardCardWidthModes(_ widthModes: [DashboardCardID: DashboardCardWidthMode]) {
        let sanitizedWidthModes = DashboardCardID.sanitizedWidthModes(widthModes)
        guard settingsStore.settings.dashboardCardWidthModes != sanitizedWidthModes else {
            return
        }

        settingsStore.settings.dashboardCardWidthModes = sanitizedWidthModes
    }

    private func persistDashboardCollapsedCards(_ collapsedCards: Set<DashboardCardID>) {
        guard settingsStore.settings.dashboardCollapsedCards != collapsedCards else {
            return
        }

        settingsStore.settings.dashboardCollapsedCards = collapsedCards
    }

    private func persistWeatherForecastExpanded(_ isExpanded: Bool) {
        guard settingsStore.settings.weatherForecastExpanded != isExpanded else {
            return
        }

        settingsStore.settings.weatherForecastExpanded = isExpanded
    }

    private func openDashboardWindow(_ destination: AppWindowDestination) {
        let sourceWindow = NSApp.keyWindow
        openAndActivateWindow(destination, with: openWindow)

        DispatchQueue.main.async {
            sourceWindow?.close()
        }
    }

    private var checkForUpdatesAction: (() -> Void)? {
        guard updatesEnabled else {
            return nil
        }

        return {
            snapshotStore.checkForUpdates()
        }
    }

    private func scheduleLocationRefresh(for location: CLLocation?) {
        guard let location, shouldScheduleLocationRefresh(for: location) else {
            return
        }

        pendingLocationRefresh = location
        locationRefreshTask?.cancel()
        locationRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else {
                return
            }

            await snapshotStore.refresh(manual: true)

            await MainActor.run {
                lastLocationRefreshLocation = location
                pendingLocationRefresh = nil
            }
        }
    }

    private func shouldScheduleLocationRefresh(for location: CLLocation) -> Bool {
        if let pendingLocationRefresh,
           hasInsignificantLocationChange(from: pendingLocationRefresh, to: location)
        {
            return false
        }

        if let lastLocationRefreshLocation,
           hasInsignificantLocationChange(from: lastLocationRefreshLocation, to: location)
        {
            return false
        }

        return true
    }

    private func hasInsignificantLocationChange(from previous: CLLocation, to current: CLLocation) -> Bool {
        previous.distance(from: current) < 250
    }
}

private struct FuelStationPreviewSheet: View {
    let station: FuelStationMapDestination
    let openInGoogleMapsAction: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var fuelTint: Color {
        station.fuelType == .diesel ? NomadTheme.teal : NomadTheme.sand
    }

    var body: some View {
        DashboardDetailSheet {
            DashboardDetailTitleHeader(
                title: station.stationName,
                details: {
                    Text(station.fuelType.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(fuelTint)

                    if let addressLine = station.addressLine {
                        Text(addressLine)
                            .font(.subheadline)
                            .foregroundStyle(NomadTheme.secondaryText)
                    }
                },
                accessory: {
                    Text("\(FuelPriceFormatting.price(station.pricePerLiter, currencyCode: station.currencyCode))/L")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(fuelTint)
                }
            )
        } content: {
            FuelStationMapView(
                stationName: station.stationName,
                coordinate: station.coordinate
            )
            .frame(width: 420, height: 280)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(NomadTheme.cardBorder.opacity(0.85), lineWidth: 1)
            )
        } actions: {
            Button("Open in Google Maps") {
                openInGoogleMapsAction()
            }
            .buttonStyle(.borderedProminent)

            Button("Close") {
                dismiss()
            }
            .buttonStyle(.bordered)

            if let updatedAt = station.updatedAt {
                Spacer(minLength: 12)

                Text("Updated \(NomadFormatters.compactClockTime(updatedAt))")
                    .font(.caption)
                    .foregroundStyle(NomadTheme.tertiaryText)
            }
        }
    }
}

private struct EmergencyHospitalPreviewSheet: View {
    let hospital: EmergencyHospitalMapDestination
    let openInGoogleMapsAction: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DashboardDetailSheet {
            DashboardDetailTitleHeader(
                title: hospital.hospitalName,
                details: {
                    if hospital.ownership != .unknown {
                        Text(hospital.ownership.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(hospital.ownership == .public ? NomadTheme.teal : NomadTheme.sand)
                    }

                    if let addressLine = hospital.addressLine {
                        Text(addressLine)
                            .font(.subheadline)
                            .foregroundStyle(NomadTheme.secondaryText)
                    }
                }
            )
        } content: {
            EmergencyHospitalMapView(
                hospitalName: hospital.hospitalName,
                coordinate: hospital.coordinate
            )
            .frame(width: 420, height: 280)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(NomadTheme.cardBorder.opacity(0.85), lineWidth: 1)
            )
        } actions: {
            Button("Open in Google Maps") {
                openInGoogleMapsAction()
            }
            .buttonStyle(.borderedProminent)

            Button("Close") {
                dismiss()
            }
            .buttonStyle(.bordered)
        }
    }
}

struct MenuBarStatusLabel: View {
    @ObservedObject var snapshotStore: DashboardSnapshotStore
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var keepAwakeController: KeepAwakeController

    var body: some View {
        let snapshot = snapshotStore.snapshot
        let settings = settingsStore.settings
        if settings.menuBarShowsHeadsUp {
            // Time-relative heads-up items (rain within the next hours, a holiday starting today) need a periodic re-evaluation.
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                label(snapshot: snapshot, showMeteredUsage: settings.showMeteredUsageInMenuBar, headsUp: DashboardInsightEngine.insights(
                    for: snapshot,
                    now: timeline.date,
                    limit: 1,
                    profile: settings.travelProfile,
                    stays: StayInsightInput(
                        countryDays: snapshotStore.visitedCountryDays,
                        settings: settings,
                        currentCountryCode: snapshot.currentCountryCode
                    ),
                    timeZoneShifts: snapshotStore.timeZoneShifts
                ).first)
            }
        } else {
            label(snapshot: snapshot, showMeteredUsage: settings.showMeteredUsageInMenuBar, headsUp: nil)
        }
    }

    private func label(snapshot: DashboardSnapshot, showMeteredUsage: Bool, headsUp: DashboardInsight?) -> some View {
        let presentation = snapshot.menuBarStatusPresentation(
            showMeteredUsage: showMeteredUsage,
            headsUp: headsUp
        )

        return HStack(spacing: 6) {
            if keepAwakeController.isActive {
                Image(systemName: "cup.and.heat.waves.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .accessibilityLabel("Keeping Mac awake")
            }
            statusIcon(for: presentation)
            if let text = presentation.text {
                Text(text)
                    .monospacedDigit()
            }
        }
    }

    private func statusIcon(for presentation: MenuBarStatusPresentation) -> some View {
        StatusSymbolView(
            systemName: presentation.symbolName,
            treatment: presentation.tone == .attention ? .warningBadge : .plain,
            size: .menuBar
        )
    }
}
