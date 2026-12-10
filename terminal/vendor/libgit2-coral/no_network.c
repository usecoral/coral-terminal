/*
 * Coral's own file, not libgit2's (terminal/vendor/LIBGIT2.md).
 *
 * Coral builds libgit2 with nothing from src/libgit2/transports or src/libgit2/streams: no sockets, no HTTP, no git
 * protocol, no SSH, no local transport. The rest of the library still names thirteen things from those folders: in
 * the list of start-up steps (libgit2.c), in the options (settings.c) and in the table of transports (transport.c).
 * They are defined here instead, so the vendored files stay as they came. The start-up steps do nothing, the options
 * are plain variables nothing reads, and every transport fails. A fetch, push or clone, which Coral never asks for,
 * ends with "Coral's libgit2 has no network or remote transports".
 *
 * Each one is declared by libgit2's own header, included below: a changed signature in a new release stops the
 * build here. A new name the library asks for stops the link of the app.
 */

#include "common.h"

#include "git2/sys/transport.h"
#include "streams/registry.h"
#include "streams/mbedtls.h"
#include "streams/openssl.h"
#include "streams/socket.h"
#include "transports/smart.h"
#include "transports/http.h"
#include "transports/ssh_libssh2.h"

/* settings.c declares these two itself. */
extern int git_socket_stream__connect_timeout;
extern int git_socket_stream__timeout;

int git_socket_stream__connect_timeout = 0;
int git_socket_stream__timeout = 0;
bool git_smart__ofs_delta_enabled = true;
bool git_http__expect_continue = false;

int git_stream_registry_global_init(void)
{
	return 0;
}

int git_socket_stream_global_init(void)
{
	return 0;
}

int git_openssl_stream_global_init(void)
{
	return 0;
}

int git_mbedtls_stream_global_init(void)
{
	return 0;
}

int git_transport_ssh_libssh2_global_init(void)
{
	return 0;
}

static int no_network(void)
{
	git_error_set(GIT_ERROR_NET, "Coral's libgit2 has no network or remote transports");
	return GIT_ENOTSUPPORTED;
}

int git_transport_smart(git_transport **out, git_remote *owner, void *payload)
{
	GIT_UNUSED(owner);
	GIT_UNUSED(payload);

	*out = NULL;
	return no_network();
}

int git_transport_local(git_transport **out, git_remote *owner, void *payload)
{
	GIT_UNUSED(owner);
	GIT_UNUSED(payload);

	*out = NULL;
	return no_network();
}

int git_smart_subtransport_http(git_smart_subtransport **out, git_transport *owner, void *param)
{
	GIT_UNUSED(owner);
	GIT_UNUSED(param);

	*out = NULL;
	return no_network();
}

int git_smart_subtransport_git(git_smart_subtransport **out, git_transport *owner, void *param)
{
	GIT_UNUSED(owner);
	GIT_UNUSED(param);

	*out = NULL;
	return no_network();
}
