#pragma once
#include <stdint.h>

// Platforms 1 macOS, 2 iOS, 3 Android, 4 Windows, 5 Linux, 6 Harmony, 7 Web.
// Postures 0 absent, 1 desktop, 2 phone, 3 tablet, 4 folded, 5 unfolded, 6 half-open.
uint8_t faber_project_posture_v1(uint8_t platform, uint8_t posture);
uint8_t faber_project_foldable_v1(uint8_t platform, uint8_t posture, uint8_t flow_foldable);
uint8_t faber_project_rank_v1(uint8_t platform);
// Viewport kind 0 desktop, 1 phone, 2 profiled Linux desktop.
uint8_t faber_project_kind_v1(uint8_t platform, uint8_t posture, uint8_t profiled);
uint16_t faber_project_dimension_v1(uint8_t kind, uint8_t height);

#include <stddef.h>
// Synchronous postorder visitor. UTF-8 spans are borrowed and can contain NUL.
// 0 null, 1 bool, 2 integer, 3 double, 4 string, 5 array, 6 object, 7 error.
// Collections report child count in integer. Object entries are key/value pairs.
typedef void (*FaberYAMLVisit)(void *, uint8_t, int64_t, double, const uint8_t *, size_t, size_t, size_t);
uint8_t faber_project_parse_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
uint8_t faber_project_validate_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
uint8_t faber_project_upgrade_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
#include <stdbool.h>
// Bits 0...6 are target IDs minus 1, then Apple marker, Next.js, tokens,
// text probe required. Bits 16...23 contain the route candidate priority.
uint32_t faber_project_probe_v1(const uint8_t *, size_t, const uint8_t *, size_t);
// 0 no executable, 1 build, 2 build with demo controls
uint8_t faber_project_recipe_v1(bool shared, bool build, bool entry, bool demo);
typedef struct { size_t start, size; uint8_t result; } FaberEra;
FaberEra faber_project_era_v1(uint8_t op, const char *text, const char *platform, const char *field, const char *version);
bool faber_era_attention_v1(bool pinned, bool era, bool floor, bool stale);
uint8_t faber_project_desktop_v1(bool linuxTarget,bool profile,bool tool,bool matching);
bool faber_project_command_v1(bool executable,bool invalid,bool blank,bool timed);
uint8_t faber_project_location_v1(bool directory,bool legacy,bool contracts);
bool faber_project_publish_v1(bool matches,bool parsed,bool current);
bool faber_project_pairs_v1(bool gtk,bool adwaita,bool qt,bool kirigami);
uint8_t faber_project_scope_v1(bool web,bool desktop,bool custom,bool manifest);
uint8_t faber_era_source_v1(uint8_t platform,uint8_t desktop,bool mac,bool ios,bool gtk);
bool faber_era_sdk_v1(int64_t minimum,int64_t target,int64_t compile);
bool faber_era_apple_v1(bool shared,bool mac,bool ios);
uint8_t faber_era_range_v1(const char *target,const char *since,const char *until,bool harmony);
const char *faber_project_starter_v1(void);
uint8_t faber_project_manifest_v1(bool loaded,bool missing,bool legacy);
bool faber_project_editable_v1(bool yaml,bool yml,bool exists);
const char *faber_project_toolkit_v1(bool gnome);
uint8_t faber_project_selection_v1(bool web,bool desktop,bool route,bool valid);
