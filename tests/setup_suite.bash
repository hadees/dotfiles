# Runs once before the suite. Tests fake HOME, so the pin helper that gh() and
# the claude-gh shim call is not where a deployed one lives; point them at the
# tracked source instead (both read GH_PIN_HELPER). git_origin_slug is inline
# in dot_functions and needs no helper.
setup_suite() {
  export GH_PIN_HELPER="$BATS_TEST_DIRNAME/../dot_local/libexec/gh-pin/executable_gh-pin-token"
}
