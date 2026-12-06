# AutoPick Pro v6.6.12 — Build 158

Based on the supplied Build 159 source. Release metadata uses Build 158 throughout.

## Changes

- Single list: repeated identical source records are displayed once, with the server-group representation preferred. Inconsistent references, member data, or group membership remain locked. Existing reservation checks remain in place.
- Request Hook: malformed JSON is reported inline rather than using an additional confirmation dialog. Confirmation remains for live PICK endpoints.
- Removed historical build reports and logs; retained source, resources, fixtures, regression tests and the GitHub Actions workflow.

## Build and verification

Use `.github/workflows/build.yml` on a macOS GitHub Actions runner. It installs the necessary tools, downloads the pinned Frida devkit, validates the source, generates the Xcode project and builds/packages the IPA.

Local checks: `node --check frida-agent.js`, `node --test --test-concurrency=1 tests/*.test.js`, `php -l server/receive-orders.php`.

Not compiled with Xcode or tested on a physical iPhone or live server in this environment.
