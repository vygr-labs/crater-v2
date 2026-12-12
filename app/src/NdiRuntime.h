// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#pragma once

#include "NdiAbi.h"

namespace crater {

// The NDI runtime's send entry points, resolved once by NdiService and shared
// by every NdiSender. The library is process-wide (NDIlib_initialize runs
// once), while each sender creates its own send instance from it. The two
// optional ones are null on runtimes that lack them: async send falls back
// to the blocking send, and tally simply never reports.
struct NdiRuntime
{
    NDIlib_send_create_fn              send_create      = nullptr;
    NDIlib_send_destroy_fn             send_destroy     = nullptr;
    NDIlib_send_send_video_v2_fn       send_video       = nullptr;
    NDIlib_send_send_video_async_v2_fn send_video_async = nullptr;   // optional
    NDIlib_send_get_tally_fn           send_get_tally   = nullptr;   // optional
};

}  // namespace crater
