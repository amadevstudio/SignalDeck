# NVMe SMART in SignalDeck

Disks now reads the NVMe SMART / Health log from local NVMe-capable controllers
through the macOS SDK's IOKit `NVMeSMARTLibExternal.h` interface and
`SMARTReadData`. The match is the advertised `NVMe SMART Capable` property,
not a hardcoded model or a privileged command. The implementation opens the
read-only SMART interface, obtains the log, releases the interface and destroys
the plugin. It does not use Identify Controller, read serial numbers, modify
disk/firmware, trigger SMART tests, install helpers, require root or transmit
data. This is NVMe only, not a generic SATA/USB bridge SMART implementation.
Controllers that do not expose this capability are not queried.

## Meaning of the readings

- **Temperature:** SMART composite Kelvin converted to Celsius. A zero or
  reserved all-ones temperature is unavailable.
- **Wear used / endurance remaining:** the controller's manufacturer-dependent
  percentage-used estimate and its clamped complement, *not an SSD failure
  probability*. Above 100 means estimated endurance exhausted but does not
  imply immediate failure; 255 represents at least that amount.
- **Spare / threshold and critical warning:** reported available spare and
  threshold (invalid percentages unavailable), full warning byte in hexadecimal
  and descriptions of all set bits, including reserved bits. The warning is
  independent of wear.
- **Lifetime host read/written:** 128-bit little-endian data-unit counters
  multiplied by 512,000 bytes per NVMe spec and converted to **decimal TB**
  (10¹² bytes), rounded to three decimal places without integer overflow. These
  are host data units, not physical NAND writes. Zero data-unit counters are
  unreported, not claimed zero lifetime bytes.
- **Power-on hours, power cycles, unsafe shutdowns, media errors, error-log
  entries, controller busy minutes:** exact unsigned 128-bit controller-reported
  values. A reported zero does not establish that the controller implements
  all counters or guarantee there have never been problems.

The standard log is decoded bytewise, without assuming host byte order, packed
alignment or 64-bit counter size. Short pages, completely blank reports and
reserved-byte-only noise are rejected rather than shown as healthy. See the
[NVM Express Base Specification 2.0c, SMART / Health Information Log](https://www.nvmexpress.org/wp-content/uploads/NVM-Express-Base-Specification-2.0c-2022.10.04-Ratified.pdf#page=196).
No serial or private identifiers appear in the UI or in logs. The generic drive
numbers are sorted by the session-local IOKit service ID (internal only), not
persistent disk identities; multiple namespaces behind one controller may
share a SMART report.

## Scheduling and lifecycle

A single detached reader runs synchronous device queries outside the main UI
thread. It collects at most six advertised services, with additional devices
reported as omitted. Snapshot requests copy the small cache under a mutex,
not while a device query is in progress. Refreshes start at most once per 30
seconds of active visibility under the existing Disks poll cadence. The UI
shows sample age, and the next refresh re-enumerates devices; hotplug changes
are reflected on refresh (up to 30 seconds plus the configured UI poll
interval). While refreshing, the last completed sample remains visible with its age.
A completion callback publishes the new batch immediately, including a failed
or empty enumeration. Reading that result never starts another device query.

Hiding or disabling Disks, sleeping and quitting invalidate the cache and any
in-flight result. A synchronous IOKit call cannot be safely interrupted from
another thread; after five seconds the UI reports timeout and discards late
completion. The old reader never publishes stale success or starts another
query after cancellation is noticed, and a stuck device cannot multiply reader
threads. If a driver never returns, restart the application to recover that
reader; otherwise the next eligible visible poll can retry after the timeout
cooldown or immediately after reopening/resetting. There is no reader timer or
background refresh when Disks is hidden/disabled.

## Verification

Pure tests cover little-endian decoding, blank/truncated/unknown reports, all
critical-warning bits, wear beyond 100, U128_MAX and rounded decimal TB,
bounded complete output rows and 30s/5s scheduling decisions. The live test
uses the same read-only UI snapshot entrypoint; actual Apple internal SSD
readings were verified without root and prior rows disappeared on deactivate.
No external NVMe controller or physical hotplug was exercised; no real eject or
write is performed by these tests.
