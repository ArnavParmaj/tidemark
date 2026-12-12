//! Built-in matcher for iOS and other simulators. Their runtimes live on separate APFS volumes a
//! disk scan never sees, and unavailable simulators can't be told apart by path, so both come
//! from `xcrun simctl` instead of a TOML rule. Each item carries its exact delete command.

use serde::Deserialize;
use std::collections::HashMap;
use std::process::Command;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SimItem {
    pub rule_id: &'static str,
    pub name: String,
    pub bytes: u64,
    /// ISO 8601, as simctl reports it.
    pub last_used: Option<String>,
    /// Simulators set up with this runtime (runtimes only).
    pub devices: u32,
    /// Run without a shell.
    pub command: Vec<String>,
    /// Runtimes only: the simulators that use it, offered as optional leftovers (spec 4.7).
    pub simulators: Vec<SimItem>,
}

pub const TIER: u8 = 2;

pub const RUNTIME_ID: &str = "xcode.simulator-runtime";
pub const RUNTIME_EXPLAIN: &str =
    "A simulator system (for example iOS 27) that Xcode downloaded to run simulators.";
pub const RUNTIME_REBUILD: &str = "Xcode offers to download it again when a project or simulator needs it (often 7 to 10 GB). Simulators that use it stop working until then.";

pub const SIMULATOR_ID: &str = "xcode.simulator";
pub const SIMULATOR_EXPLAIN: &str =
    "A simulator set up with this system, with the apps and data installed on it.";

pub const UNAVAILABLE_ID: &str = "xcode.unavailable-simulator";
pub const UNAVAILABLE_EXPLAIN: &str =
    "A simulator whose system is no longer installed, so it can't start any more.";
pub const UNAVAILABLE_REBUILD: &str =
    "Nothing to get back: it can't run. Its apps and data are removed with it.";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Runtime {
    identifier: String,
    runtime_identifier: String,
    version: String,
    build: String,
    size_bytes: u64,
    deletable: bool,
    last_used_at: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Device {
    udid: String,
    name: String,
    #[serde(default = "yes")]
    is_available: bool,
    #[serde(default)]
    data_path_size: u64,
    last_used_at: Option<String>,
}

fn yes() -> bool {
    true
}

#[derive(Deserialize)]
struct Devices {
    devices: HashMap<String, Vec<Device>>,
}

/// `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS`.
fn platform(runtime_identifier: &str) -> &str {
    runtime_identifier
        .rsplit('.')
        .next()
        .and_then(|s| s.split('-').next())
        .unwrap_or("Simulator")
}

/// From `xcrun simctl runtime list -j` and `xcrun simctl list devices -j`, largest first.
pub fn parse(runtimes_json: &str, devices_json: &str) -> Result<Vec<SimItem>, String> {
    let runtimes: HashMap<String, Runtime> =
        serde_json::from_str(runtimes_json).map_err(|e| format!("runtime list: {e}"))?;
    let devices: Devices =
        serde_json::from_str(devices_json).map_err(|e| format!("device list: {e}"))?;
    let mut out = Vec::new();
    for r in runtimes.into_values().filter(|r| r.deletable) {
        let sims: Vec<SimItem> = devices
            .devices
            .get(&r.runtime_identifier)
            .into_iter()
            .flatten()
            .map(|d| SimItem {
                rule_id: SIMULATOR_ID,
                name: d.name.clone(),
                bytes: d.data_path_size,
                last_used: d.last_used_at.clone(),
                devices: 0,
                command: ["xcrun", "simctl", "delete", &d.udid]
                    .map(String::from)
                    .to_vec(),
                simulators: Vec::new(),
            })
            .collect();
        out.push(SimItem {
            rule_id: RUNTIME_ID,
            name: format!(
                "{} {} ({})",
                platform(&r.runtime_identifier),
                r.version,
                r.build
            ),
            bytes: r.size_bytes,
            last_used: r.last_used_at,
            devices: sims.len() as u32,
            command: ["xcrun", "simctl", "runtime", "delete", &r.identifier]
                .map(String::from)
                .to_vec(),
            simulators: sims,
        });
    }
    for d in devices
        .devices
        .into_values()
        .flatten()
        .filter(|d| !d.is_available)
    {
        out.push(SimItem {
            rule_id: UNAVAILABLE_ID,
            name: d.name,
            bytes: d.data_path_size,
            last_used: d.last_used_at,
            devices: 0,
            command: ["xcrun", "simctl", "delete", &d.udid]
                .map(String::from)
                .to_vec(),
            simulators: Vec::new(),
        });
    }
    out.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.name.cmp(&b.name)));
    Ok(out)
}

/// Asks `xcrun simctl` on this Mac. Empty when Xcode or its command line tools are missing.
pub fn find() -> Vec<SimItem> {
    let run = |args: &[&str]| {
        Command::new("xcrun")
            .args(args)
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
    };
    match (
        run(&["simctl", "runtime", "list", "-j"]),
        run(&["simctl", "list", "devices", "-j"]),
    ) {
        (Some(r), Some(d)) => parse(&r, &d).unwrap_or_default(),
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Shapes copied from Xcode 27's simctl output, trimmed.
    const RUNTIMES: &str = r#"{
      "2B43906A-05A2-4A5E-8B47-94F86AE70CC0": {
        "build": "24A434", "deletable": true, "identifier": "2B43906A-05A2-4A5E-8B47-94F86AE70CC0",
        "kind": "Patchable Cryptex Disk Image", "lastUsedAt": "2026-11-06T20:54:42Z",
        "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
        "sizeBytes": 8067000161, "state": "Ready", "version": "27.0"
      },
      "9C1E0000-0000-0000-0000-000000000001": {
        "build": "23R352", "deletable": false, "identifier": "9C1E0000-0000-0000-0000-000000000001",
        "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.watchOS-12-0",
        "sizeBytes": 4000000000, "state": "Ready", "version": "12.0"
      },
      "AB000000-0000-0000-0000-000000000002": {
        "build": "22A3354", "deletable": true, "identifier": "AB000000-0000-0000-0000-000000000002",
        "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.tvOS-26-0",
        "sizeBytes": 3000000000, "version": "26.0"
      }
    }"#;
    const DEVICES: &str = r#"{"devices": {
      "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
        {"udid": "B3E7239F-FDD0-4076-9E23-DDCB661F0743", "name": "iPhone 18 Pro", "isAvailable": true,
         "dataPathSize": 18337792, "lastUsedAt": "2026-12-07T07:26:18Z", "state": "Shutdown"},
        {"udid": "C0000000-0000-0000-0000-000000000003", "name": "iPad Air", "isAvailable": true, "state": "Shutdown"}
      ],
      "com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
        {"udid": "D0000000-0000-0000-0000-000000000004", "name": "iPhone 15", "isAvailable": false,
         "availabilityError": "runtime profile not found", "dataPathSize": 912000000, "state": "Shutdown"}
      ]
    }}"#;

    #[test]
    fn runtimes_and_unavailable_simulators() {
        let items = parse(RUNTIMES, DEVICES).unwrap();
        let names: Vec<&str> = items.iter().map(|i| i.name.as_str()).collect();
        // Largest first; the runtime that is not deletable is left out.
        assert_eq!(
            names,
            ["iOS 27.0 (24A434)", "tvOS 26.0 (22A3354)", "iPhone 15"]
        );
        assert_eq!(items[0].devices, 2);
        let sims: Vec<&str> = items[0]
            .simulators
            .iter()
            .map(|s| s.name.as_str())
            .collect();
        assert_eq!(sims, ["iPhone 18 Pro", "iPad Air"]);
        assert_eq!(
            items[0].simulators[0].command,
            [
                "xcrun",
                "simctl",
                "delete",
                "B3E7239F-FDD0-4076-9E23-DDCB661F0743"
            ]
        );
        assert_eq!(items[0].bytes, 8067000161);
        assert_eq!(
            items[0].command,
            [
                "xcrun",
                "simctl",
                "runtime",
                "delete",
                "2B43906A-05A2-4A5E-8B47-94F86AE70CC0"
            ]
        );
        assert_eq!(items[2].rule_id, UNAVAILABLE_ID);
        assert_eq!(
            items[2].command,
            [
                "xcrun",
                "simctl",
                "delete",
                "D0000000-0000-0000-0000-000000000004"
            ]
        );
    }

    #[test]
    fn bad_json_is_an_error() {
        assert!(parse("[]", "{}").is_err());
    }
}
