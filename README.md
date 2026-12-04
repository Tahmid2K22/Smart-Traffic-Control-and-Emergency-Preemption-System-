# E-Ambulance — Smart Ambulance Management & IoT Traffic Preemption System

An integrated **Flutter** mobile application, **Firebase + Supabase** backend, and **ESP32** IoT traffic-light preemption system designed to reduce emergency medical response times in urban traffic.

---

## Overview

In congested cities, emergency medical response is often delayed by fragmented ambulance dispatch, lack of coordination with hospitals, and ambulances getting stuck at fixed-timer traffic signals. **E-Ambulance** unifies emergency dispatch and traffic signal priority in a single platform:

- **Patients & Guests** can discover nearby hospitals and emergency services (including 999 support), book ambulances in real time, see live route traffic conditions, and track their ambulance on the map.
- **Ambulance Drivers** receive dispatch requests, navigate with live traffic overlays and congestion status, and trigger **geofenced green-light preemption** at intersections along their route.
- **Traffic Police Officers** receive targeted alerts when an ambulance approaches their assigned intersection and can monitor or manually release signal overrides.
- **Hospital Staff & Administrators** manage ambulance operations, driver approvals, National ID (NID) verification, and activity logs.
- **ESP32 Intersection Controllers** listen to Firebase Realtime Database (RTDB) preemption commands with autonomous signal cycling, non-blocking network recovery, 5-second post-exit release, and a 90-second fail-safe watchdog timer.

---

## Key Features

### Mobile Application (Flutter)
- **Role-Based Dashboards:** Dedicated workflows for Patients, Guest Users, Drivers, Hospital Staff, Traffic Police Officers, and Admins.
- **Real-Time Ambulance Booking & Tracking:** Live GPS location streaming, dynamic dispatch radius expansion, and in-app chat between patient and driver.
- **Live Traffic Jam Detection & Map Overlays:**
  - Google Maps live traffic layer (`trafficEnabled: true`) across booking, tracking, and nearby places maps.
  - Route congestion classification (`Clear traffic`, `Moderate traffic`, `Heavy traffic jam`) with delay estimates using Google Directions `duration` vs. `duration_in_traffic`.
- **Nearby Hospital & Emergency Discovery:** Search and view nearby hospitals and emergency services on an interactive map.
- **NID Verification:** Automated Bangladesh National ID (NID) scanning using Groq Vision (`GROQ_API_KEY`).

### IoT Traffic Signal Preemption (ESP32)
- **Route-Aware Geofenced Preemption:** Triggers green-light priority for intersections along the active ambulance route within a ~1 km zone.
- **Fail-Safe Firmware:** Autonomous traffic-light cycling when offline, automatic release after ambulance exit, and a 90-second hardware safety timeout.

---

## Tech Stack

| Layer | Technology |
| --- | --- |
| **Mobile App** | Flutter (Dart SDK `^3.13.3`), Google Maps Flutter, Geolocator, Flutter Map |
| **Auth & Core DB** | Firebase Auth, Cloud Firestore |
| **Realtime Preemption** | Firebase Realtime Database (RTDB) |
| **Dispatch & Verification** | Supabase (`supabase_flutter`), Groq Vision API |
| **Routing & Geocoding** | OSRM, OpenStreetMap Nominatim, Google Directions API |
| **IoT Hardware** | ESP32 microcontroller (`traffic_light_firmware/`) |

---

## Project Structure

```text
ambulance_dashboard/
├── lib/
│   ├── constants/               # App config, colors, and constants
│   ├── models/                  # Data models (requests, users, intersections, etc.)
│   ├── pages/                   # Role dashboards, booking, tracking, chat, nearby places
│   ├── services/                # Firebase, Supabase, routing, traffic, NID, & preemption services
│   └── widgets/                 # Reusable UI components (e.g., TrafficStatusBadge)
├── test/                        # Unit, widget, firmware, and rules tests
├── traffic_light_firmware/      # ESP32 traffic-light controller firmware
├── supabase/functions/          # Supabase Edge Functions
├── functions/                   # Firebase Cloud Functions
├── docs/                        # Database schemas, RTDB rules, and firmware setup guides
├── System Project Report/       # LaTeX project report and BibTeX references
├── .env.example                 # Template for required environment variables
└── pubspec.yaml
```

---

## Getting Started

### 1. Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `^3.13.3`)
- Android Studio / Xcode (for running on an emulator or physical device)
- A configured **Firebase** project (Auth, Firestore, Realtime Database)
- A **Supabase** project (see [docs/supabase_schema.sql](docs/supabase_schema.sql))
- A **Google Maps API Key** with Maps SDK and Directions API enabled
- A **Groq API Key** (for NID card scanning)

### 2. Configure Environment Variables
Copy `.env.example` to `.env` in `ambulance_dashboard/` and fill in your credentials:

```bash
cp .env.example .env
```

Required variables in `.env`:
```env
GOOGLE_MAPS_API_KEY=YOUR_GOOGLE_MAPS_API_KEY
SUPABASE_URL=YOUR_SUPABASE_URL
SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_KEY
GROQ_API_KEY=YOUR_GROQ_API_KEY
GROQ_VISION_MODEL=qwen/qwen3.8-27b
```

> **Note:** `.env` is listed in `.gitignore` and should never be committed to version control.

### 3. Install Dependencies & Run

```bash
cd ambulance_dashboard
flutter pub get
flutter run
```

---

## Testing & Verification

Run the unit and widget test suite:

```bash
flutter test
```

Run static analysis:

```bash
flutter analyze
```

---

## Documentation & Firmware Setup

Detailed setup guides and schemas are available in `docs/`:
- [Traffic Light Firmware Guide](docs/traffic_light_firmware.md)
- [Firebase RTDB Traffic Setup](docs/rtdb_traffic_setup.md)
- [Intersections Reference](docs/intersections.md)
- [Supabase Schema](docs/supabase_schema.sql) & [NID Verification SQL](docs/nid_verification.sql)

---

## Contributors

- **Tahmid Hossain Chowdhury Mahin** (`Tahmid2K22`)
- **Sheikh Ahad Al Nabil** (`Nabil2207120`)
- **Supervisor:** Md. Sakhawat Hossain
