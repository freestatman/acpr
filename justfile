# acpr task runner (https://just.systems)

set shell := ["bash", "-euo", "pipefail", "-c"]
set script-interpreter := ["bash", "-euo", "pipefail"]
set lazy
set no-exit-message

default_port := env("ACPR_PORT", "3838")
default_host := env("ACPR_HOST", "127.0.0.1")
tailscale := `command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale`

alias e := example
alias app := app-playground

[default]
[private]
_default:
    @{{ just_executable() }} --justfile {{ quote(justfile()) }} --list --unsorted

# Regenerate NAMESPACE and man/*.Rd via roxygen2
[group('dev')]
doc:
    Rscript -e 'roxygen2::roxygenise()'

# Run full automated test suite (subscription-free)
[arg('filter', help='Optional testthat filename filter')]
[group('dev')]
[script('Rscript')]
test filter="":
    filter <- "{{ filter }}"
    if (nzchar(filter)) {
      testthat::test_local(filter = filter)
    } else {
      testthat::test_local()
    }

# Run CRAN-style R CMD check (fails on NOTE by default)
[arg('error_on', long='error-on', pattern='note|warning|error', help='Minimum severity that fails the check')]
[group('dev')]
[script('Rscript')]
check error_on="note": doc
    res <- rcmdcheck::rcmdcheck(args = "--no-manual", error_on = "{{ error_on }}")
    print(res)

# Install acpr locally from source
[group('dev')]
install:
    R CMD INSTALL --no-multiarch .

# Install the pinned acpx CLI into acpr's managed directory
[group('acpx')]
install-acpx:
    Rscript -e 'pkgload::load_all(quiet = TRUE); acp_install()'

# Run acp_sitrep() diagnostics
[group('acpx')]
sitrep:
    Rscript -e 'pkgload::load_all(quiet = TRUE); acp_sitrep()'

# Run live 2-turn verification against locally authenticated Codex & Antigravity
[group('acpx')]
test-live:
    Rscript inst/scripts/test-live-agents.R

# List commands to launch example apps (or launch one by directory name)
[arg('name', help='Example app directory under inst/examples/ (omit to list all)')]
[arg('host', long, short='H', help='Host interface to bind (default: 127.0.0.1, env: ACPR_HOST)')]
[arg('port', long, short, pattern='^[0-9]+$', help='Port to listen on (default: 3838, env: ACPR_PORT)')]
[group('examples')]
[script]
example name="" port=default_port host=default_host:
    name="{{ name }}"
    if [ -z "$name" ]; then
      {{ quote(just_executable()) }} --justfile {{ quote(justfile()) }} \
        --list --unsorted --group examples \
        --list-heading $'Example app recipes:\n'
      echo ""
      echo "Launch any app in inst/examples/ by directory name:"
      for app_file in inst/examples/*/app.R; do
        [ -f "$app_file" ] || continue
        app_dir=$(basename "$(dirname "$app_file")")
        printf "    just example %-22s # or: just e %s [-p PORT] [-H HOST]\n" "$app_dir" "$app_dir"
      done
      echo ""
      echo "Options (for any example recipe):"
      printf "    -p, --port PORT   Port to listen on (default: %s, env: ACPR_PORT)\n" "{{ default_port }}"
      printf "    -H, --host HOST   Host interface to bind (default: %s, env: ACPR_HOST)\n" "{{ default_host }}"
    else
      if [[ "$name" == */* || "$name" == "." || "$name" == ".." ]] || [ ! -f "inst/examples/$name/app.R" ]; then
        echo "Unknown example app: '$name'" >&2
        echo "Available example apps:" >&2
        for app_file in inst/examples/*/app.R; do
          [ -f "$app_file" ] || continue
          echo "  - $(basename "$(dirname "$app_file")")" >&2
        done
        exit 1
      fi
      {{ quote(just_executable()) }} --justfile {{ quote(justfile()) }} \
        _run-app "$name" "{{ port }}" "{{ host }}"
    fi

# Launch the minimal chat example app locally (agent via ACPR_AGENT)
[arg('host', long, short='H', help='Host interface to bind (default: 127.0.0.1, env: ACPR_HOST)')]
[arg('port', long, short, pattern='^[0-9]+$', help='Port to listen on (default: 3838, env: ACPR_PORT)')]
[group('examples')]
app-chat port=default_port host=default_host: (_run-app "chat" port host)

# Launch the full-feature playground example app locally
[arg('host', long, short='H', help='Host interface to bind (default: 127.0.0.1, env: ACPR_HOST)')]
[arg('port', long, short, pattern='^[0-9]+$', help='Port to listen on (default: 3838, env: ACPR_PORT)')]
[group('examples')]
app-playground port=default_port host=default_host: (_run-app "playground" port host)

[private]
[script('Rscript')]
_run-app name port=default_port host=default_host:
    pkgload::load_all(quiet = TRUE)
    shiny::runApp(
      system.file("examples/{{ name }}", package = "acpr"),
      host = "{{ host }}",
      port = {{ port }}L,
      launch.browser = TRUE
    )

# Expose local Shiny port over Tailscale (tailnet-only HTTPS)
[arg('port', long, short, pattern='^[0-9]+$', help='Local Shiny port to expose (default: 3838, env: ACPR_PORT)')]
[group('tailscale')]
[script]
tailscale-serve port=default_port:
    {{ quote(tailscale) }} serve --bg "{{ port }}"
    {{ quote(tailscale) }} serve status

# Disable Tailscale HTTPS proxy
[group('tailscale')]
tailscale-off:
    {{ quote(tailscale) }} serve --https=443 off
