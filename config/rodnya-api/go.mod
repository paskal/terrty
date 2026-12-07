module github.com/paskal/terrty/config/rodnya-api

go 1.27

// keep listeners on plain TCP: Go enables Multipath TCP on Linux listen sockets by default since 1.24,
// and the demonstrated CVE-2026-98432 exploit goes through MPTCP; GODEBUG=multipathtcp=2 at run time restores it
godebug multipathtcp=0

require (
	github.com/go-pkgz/lgr v0.13.0
	github.com/jessevdk/go-flags v1.6.1
	github.com/stretchr/testify v1.12.1
	golang.org/x/time v0.16.0
)

require (
	go.yaml.in/yaml/v3 v3.0.5 // indirect
	golang.org/x/sys v0.21.0 // indirect
)
