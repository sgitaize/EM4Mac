/* em4_version.c - the version of this build ("9ce66dd-dirty", "21.11.2026"), put in by the Makefile
 * (EM4_VERSION / EM4_VERSION_DATE, stamp file $(RTOBJ)/version.stamp: only this object is rebuilt when the
 * commit, the dirty state or the day changes). Shown in the main menu (em4_progress.c), first line of em4.log,
 * Info.plist of the app (tools/make_app.sh), and read by the launcher. */
#ifndef EM4_VERSION
#define EM4_VERSION "dev"
#endif
#ifndef EM4_VERSION_DATE
#define EM4_VERSION_DATE ""
#endif
const char em4_version[] = EM4_VERSION;
const char em4_version_date[] = EM4_VERSION_DATE;
