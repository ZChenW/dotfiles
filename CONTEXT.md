# Dotfiles Installation

The vocabulary used to describe installation scopes and machine-specific setup choices in this repository.

## Language

**Lightweight installation profile**:
A machine profile for resource-constrained systems that retains the core desktop and daily-use capabilities while excluding heavyweight or optional software. It remains the machine's software scope across initial setup and later package synchronization.
_Avoid_: Minimal update, minimal install

**Standard installation profile**:
The default machine profile containing the repository's complete portable software scope.
_Avoid_: Full profile, full packages

**Personal installation profile**:
A machine profile for a personal main machine: the Lightweight-like development scope plus personal apps and browsers, without the Standard profile's test-bench duplicates (extra terminals, compositors, the KDE keyring) or its specialist toolchains. Like Lightweight, it owns one manifest that is both its install list and its snapshot output.
_Avoid_: Workstation profile, P16 profile

**Lightweight daily development machine**:
A resource-constrained computer intended for routine coding, browsing, communication, and desktop use rather than gaming, media production, or heavyweight specialist workloads.
_Avoid_: Minimal computer, full workstation

**Bootstrap**:
The step before installation that turns an empty disk into a bootable Arch system with the machine's hardware packages, then hands over to installation on the first login.
_Avoid_: Base install, setup

**Update**:
The consumption flow that brings repository state onto the current machine without publishing that machine's local state.
_Avoid_: Two-way sync, snapshot

**Snapshot**:
The publication flow that captures a machine's managed state into the repository for other machines to consume.
_Avoid_: Update, backup

**Install record**:
What the last successful install or Update put on a machine: the repository commit and a hash of every managed file (`applied.json`). Update and Snapshot compare the live files and the repository against it to tell a local change from a repository change.
_Avoid_: State file, cache, base

**Local change**:
A managed file edited on this machine since its install record and not yet captured by Snapshot. Update keeps it; Snapshot publishes it.
_Avoid_: Drift, dirty file

**Conflict**:
A managed file changed both on this machine and in the repository since the install record. Update and Snapshot stop on it unless forced.
_Avoid_: Merge conflict
