# Both command-line runners compile Core with swiftc outside the Xcode project.
swift build --package-path Tests/Dependencies >&2
deps="$(swift build --package-path Tests/Dependencies --show-bin-path)"
if [[ -f "$deps/ZIPFoundation.o" ]]; then
  zip_flags=(-I "$deps" "$deps/ZIPFoundation.o")
else
  zip_flags=(-I "$deps/Modules" "$deps"/ZIPFoundation.build/*.swift.o)
fi
