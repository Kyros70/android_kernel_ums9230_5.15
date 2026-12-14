Prebuilt 5.15 GKI vendor modules taken from the INOI A35 stock firmware (vendor_dlkm, Android 13,
kernel 5.15.185-android13-8). M5A uses the same Chipone ICNL9916 TDDI touch/display and a Chipone
fingerprint sensor; no 5.15 source for either is available, only these binaries.

- icnl9916-tddi.ko   touch (compatible "chipone_tddi")
- chipone_fp.ko      fingerprint (compatible "chipone,fingerprint")

scripts/build_m5a_515.sh rewrites their vermagic to the freshly built kernel and writes
dist/logs/prebuilt_modules_check.txt listing any symbol CRC that does not match the new kernel's
Module.symvers. A non-empty mismatch list means the module will be rejected at load time.
