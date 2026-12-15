#pragma once

#include <KConfig>
#include <kconfig_version.h>

namespace wekde
{

// Writes pending entries to disk now. KConfig 6.33 split sync() into
// syncNow()/syncLater() and deprecated sync(); older Frameworks (Debian
// trixie ships 6.13) only have sync().
inline bool syncConfigNow(KConfig& cfg) {
#if KCONFIG_VERSION >= QT_VERSION_CHECK(6, 33, 0)
    return cfg.syncNow();
#else
    return cfg.sync();
#endif
}

} // namespace wekde
