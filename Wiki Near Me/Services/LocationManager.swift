//
//  LocationManager.swift
//  Wiki Near Me
//
//  Created on December 27, 2025.
//

import Foundation
import CoreLocation
import SwiftUI
import Observation

/// Manages location permissions and one-time location fetching
@MainActor
@Observable
class LocationManager: NSObject {
    var currentLocation: CLLocationCoordinate2D?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var isUsingDemoLocation = false
    var locationError: String?
    
    private let locationManager = CLLocationManager()
    // Multiple callers can await a fix at once (e.g. the initial .task and a
    // "use current location" tap). They coalesce onto one request and all
    // receive the same result, instead of an earlier caller being failed out.
    private var locationContinuations: [CheckedContinuation<CLLocationCoordinate2D?, Never>] = []
    
    // Demo location: New York City (Times Square)
    static let demoLocation = CLLocationCoordinate2D(latitude: 40.7580, longitude: -73.9855)
    
    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        authorizationStatus = locationManager.authorizationStatus
    }
    
    /// Request location permission if needed
    func requestPermissionIfNeeded() {
        switch authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            // Use demo location
            currentLocation = Self.demoLocation
            isUsingDemoLocation = true
        case .authorizedWhenInUse, .authorizedAlways:
            // Already authorized
            break
        @unknown default:
            break
        }
    }
    
    /// Fetch location once (one-time fix)
    func fetchLocation() async -> CLLocationCoordinate2D? {
        locationError = nil
        
        // Check authorization
        switch authorizationStatus {
        case .denied, .restricted:
            isUsingDemoLocation = true
            currentLocation = Self.demoLocation
            return Self.demoLocation
            
        case .notDetermined:
            // Request permission and wait for response
            return await withCheckedContinuation { continuation in
                // Store continuation temporarily to resume after authorization
                Task { @MainActor in
                    requestPermissionIfNeeded()
                    
                    // Poll for authorization change (up to 30 seconds)
                    for _ in 0..<60 {
                        try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s
                        
                        // Check if authorization changed
                        if authorizationStatus != .notDetermined {
                            break
                        }
                    }
                    
                    // After authorization is determined, fetch location or use demo
                    if authorizationStatus == .denied || authorizationStatus == .restricted {
                        isUsingDemoLocation = true
                        currentLocation = Self.demoLocation
                        continuation.resume(returning: Self.demoLocation)
                    } else if authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways {
                        // Now fetch the actual location
                        if let location = await self.performLocationFetch() {
                            isUsingDemoLocation = false
                            currentLocation = location
                            continuation.resume(returning: location)
                        } else {
                            // Fall back to demo if fetch fails
                            isUsingDemoLocation = true
                            currentLocation = Self.demoLocation
                            continuation.resume(returning: Self.demoLocation)
                        }
                    } else {
                        // Still not determined after timeout - use demo
                        isUsingDemoLocation = true
                        currentLocation = Self.demoLocation
                        continuation.resume(returning: Self.demoLocation)
                    }
                }
            }
            
        case .authorizedWhenInUse, .authorizedAlways:
            // Already authorized - fetch location
            if let location = await performLocationFetch() {
                isUsingDemoLocation = false
                currentLocation = location
                return location
            } else {
                // Fall back to demo on error
                isUsingDemoLocation = true
                currentLocation = Self.demoLocation
                return Self.demoLocation
            }
            
        @unknown default:
            isUsingDemoLocation = true
            currentLocation = Self.demoLocation
            return Self.demoLocation
        }
    }
    
    /// Helper to perform the actual location fetch
    private func performLocationFetch() async -> CLLocationCoordinate2D? {
        return await withCheckedContinuation { continuation in
            locationContinuations.append(continuation)
            // Only one in-flight request; additional callers join the same one.
            if locationContinuations.count == 1 {
                locationManager.requestLocation()
            }
        }
    }

    /// Deliver a result to every awaiting caller and clear the queue.
    private func resumeLocationWaiters(with coordinate: CLLocationCoordinate2D?) {
        let waiters = locationContinuations
        locationContinuations.removeAll()
        for waiter in waiters {
            waiter.resume(returning: coordinate)
        }
    }
    
    /// Reset to use current location (stop using demo)
    func useCurrentLocation() {
        isUsingDemoLocation = false
        locationError = nil
        Task {
            _ = await fetchLocation()
        }
    }
    
    /// Open Settings app for location permissions
    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension LocationManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            authorizationStatus = manager.authorizationStatus
            
            // If denied/restricted, switch to demo mode
            if authorizationStatus == .denied || authorizationStatus == .restricted {
                isUsingDemoLocation = true
                currentLocation = Self.demoLocation
            }
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else {
                resumeLocationWaiters(with: nil)
                return
            }

            currentLocation = location.coordinate
            isUsingDemoLocation = false
            resumeLocationWaiters(with: location.coordinate)

            // Stop updating after one fix
            manager.stopUpdatingLocation()
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            locationError = error.localizedDescription

            // Fall back to demo location on error
            currentLocation = Self.demoLocation
            isUsingDemoLocation = true

            resumeLocationWaiters(with: Self.demoLocation)

            manager.stopUpdatingLocation()
        }
    }
}
