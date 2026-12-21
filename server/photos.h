#ifndef VIDEOVAULT_PHOTOS_H
#define VIDEOVAULT_PHOTOS_H

// Minimal PhotoKit bridge. Every function returns a malloc'ed JSON string
// (free with vv_free) so all policy decisions stay in the Rust CLI.
const char *vv_auth_status(void);
const char *vv_auth_request(void);
const char *vv_assets(const char *album);
const char *vv_export_resource(const char *uuid, int type, const char *out_path);
const char *vv_import(const char *spec_path);
const char *vv_fetch(const char *uuids_json);
const char *vv_delete(const char *uuids_json);
void vv_free(const char *p);

#endif
