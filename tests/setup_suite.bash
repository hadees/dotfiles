# Runs once before the suite. Tests fake HOME, so the pin helper that
# git_origin_slug and gh() call is not where a deployed one lives; point them
# at the tracked source instead (dot_functions reads GH_PIN_HELPER).
setup_suite() {
  export GH_PIN_HELPER="$BATS_TEST_DIRNAME/../dot_local/libexec/gh-pin/executable_gh-pin-token"
}
