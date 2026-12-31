-- SPDX-License-Identifier: GPL-2.0-only

--- What each panel needs to draw something real in a span sweep. Other
--- panels get a label only.
return {
    ["state"] = {
        "      entries:",
        "        - label: MODE",
        "          states:",
        "            - switch: SA^",
        "              text: LOW",
        "            - switch: SA-",
        "              text: MID",
        "            - switch: SAv",
        "              text: HIGH",
    },
    ["metric"] = { "      metrics:", "        - source: RxBt", "          label: Probe" },
    ["flight-timer"] = { "      label: Probe", "      timer: 0" },
    ["flight-mode"] = { "      label: Probe" },
    ["flight-counter"] = { "      label: FLT" },
    ["tx-battery"] = { "      label: Probe" },
    ["trim-panel"] = { "      label: Probe", "      trim1: trim-ail" },
    ["model-identity"] = { "      label: Probe" },
    ["rx-battery"] = { "      label: Probe", "      source: Cels" },
    ["link-status"] = { "      label: Probe", "      rssiSource: RSSI", "      qualitySource: RQly" },
    ["navigation"] = { "      label: Probe", "      source: GPS" },
    ["heartbeat"] = { "      label: Probe" },
    ["placeholder"] = { "      label: Probe" },
    ["theme-showcase"] = {},
}
