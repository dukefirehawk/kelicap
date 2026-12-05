# Change Log

## 2.1.0

Released with the other Kelicap packages, as 2.1.0.

### Fixes in 2.1.0

* **SDK:** Requires Dart 3.14.0 or later, where 2.0.1 required Dart 3.13.0. Users of Dart 3.13 keep getting 2.0.1
* **Dependencies:** Requires `kelicap` 2.1.0

## 2.0.1

No changes. Released with the other Kelicap packages, as 2.0.1, and requires `kelicap` 2.0.1.

## 2.0.0

### Breaking changes in 2.0.0

* **Breaking:** Requires `kelicap` 2.0.0, which adds signals, and `kelicap_compiler` 2.0.0. No other changes

## 1.1.5

### Fixes in 1.1.5

* **Pubspec:** The package links to its documentation on the [Kelicap documentation](https://dukefirehawk.gitbook.io/kelicap-docs) site, from pub.dev, where it linked to the GitHub repository of the docs

## 1.1.4

No changes. Released with the other Kelicap packages, which share its version.

## 1.1.3

### Fixes in 1.1.3

* **Router:** A root `<router-outlet>` that is destroyed and recreated, such as under `*ngIf`, navigates without calling the destroyed components' lifecycle methods, where it could throw and render nothing
* **Location:** `Location.subscribe` can be called more than once, including alongside the router, where it threw `Bad state: Stream has already been listened to`

## 1.1.2

No changes. Released with the other Kelicap packages, which share its version.

## 1.1.1

* chore: Add documentation link
* chore: Update README

## 1.1.0

* chore: Upgrade min sdk to 3.13.0 and other dependency upgrades

## 1.0.2

* fix: Update build.yaml

## 1.0.1

* chore: Update `pubspec.yaml` description

## 1.0.0

* chore: Initial release
