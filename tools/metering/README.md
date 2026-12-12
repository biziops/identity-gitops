# Collector dependency

[Bifurcate](https://bifurc.org/) owns collector source, tests, builds and provenance.
Run `python3 tools/metering/import_release.py 0.4.1` from a clean task checkout to verify the upstream wheel and refresh the lock and rendered manifests. Review the resulting diff. Never maintain the generated Python payload here. Only the customer configuration, queue, mounts and deployment policy belong to this repository.
