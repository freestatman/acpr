# acpr task runner (https://just.systems)

set shell := ["bash", "-euo", "pipefail", "-c"]

# List available recipes
default:
    @just --list

# Regenerate NAMESPACE and man/*.Rd via roxygen2
doc:
    Rscript -e 'roxygen2::roxygenise()'

# Run full automated test suite (subscription-free)
test filter="":
    #!/usr/bin/env bash
    if [ -n "{{filter}}" ]; then
      Rscript -e 'testthat::test_local(filter = "{{filter}}")'
    else
      Rscript -e 'testthat::test_local()'
    fi

# Run CRAN-style R CMD check (fails on any NOTE/WARNING/ERROR)
check: doc
    Rscript -e 'res <- rcmdcheck::rcmdcheck(args = "--no-manual", error_on = "note"); print(res)'

# Install acpr locally from source
install:
    R CMD INSTALL --no-multiarch .

# Install the pinned acpx CLI into acpr's managed directory
install-acpx:
    Rscript -e 'pkgload::load_all(quiet = TRUE); acp_install()'

# Run acp_sitrep() diagnostics
sitrep:
    Rscript -e 'pkgload::load_all(quiet = TRUE); acp_sitrep()'

# Run live 2-turn verification against locally authenticated Codex & Antigravity
test-live:
    Rscript inst/scripts/test-live-agents.R

# Launch the shinychat example app locally (default port 3838)
app port="3838" host="127.0.0.1":
    Rscript -e 'pkgload::load_all(quiet = TRUE); shiny::runApp(system.file("examples/shinychat-basic", package = "acpr"), host = "{{host}}", port = {{port}}, launch.browser = TRUE)'

# Expose local Shiny port over Tailscale (tailnet-only HTTPS)
tailscale-serve port="3838":
    #!/usr/bin/env bash
    TS=$(command -v tailscale || echo "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    "$TS" serve --bg {{port}}
    "$TS" serve status

# Disable Tailscale HTTPS proxy
tailscale-off:
    #!/usr/bin/env bash
    TS=$(command -v tailscale || echo "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    "$TS" serve --https=443 off
