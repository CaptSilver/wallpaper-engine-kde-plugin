#include <lz4.h>
#include <mpv/client.h>

// The headers under the fake prefix define these markers. A system-installed
// mpv or lz4 would satisfy the includes but not the markers, so picking the
// wrong copy is a compile error instead of a silent pass.
#ifndef FAKE_PREFIX_MPV
#    error "mpv/client.h did not come from the pkg-config prefix"
#endif
#ifndef FAKE_PREFIX_LZ4
#    error "lz4.h did not come from the pkg-config prefix"
#endif

int probe() { return static_cast<int>(mpv_client_api_version()) + LZ4_versionNumber(); }
