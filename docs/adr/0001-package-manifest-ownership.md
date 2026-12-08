# Keep package manifest ownership profile-specific

Each machine profile owns its package snapshot output: Standard machines refresh only the Standard manifests, while Lightweight machines refresh only `packages/arch-lightweight.txt` and Personal machines only `packages/arch-personal.txt`. Every export derives from the machine's explicitly installed packages, excludes machine-local and globally excluded packages, and exposes its diff for review before commit. This preserves automatic snapshots on every computer without allowing one profile to overwrite or silently expand another.
