/* An Apple TV has two players: libmpv (platform/apple/video_apple.c) and AetherEngine, which has HDR and Dolby Vision.
   video_tvos.m is what the app calls and picks one, so libmpv's functions take other names here. Included before
   core/video.h, whose declarations then become these. */
#ifndef SB_VIDEO_MPV_NAMES_H
#define SB_VIDEO_MPV_NAMES_H
// clang-format off
#define video_audio_current mpvv_audio_current
#define video_audio_tracks mpvv_audio_tracks
#define video_audio_unsupported mpvv_audio_unsupported
#define video_buffer_ahead mpvv_buffer_ahead
#define video_buffered_end mpvv_buffered_end
#define video_duration mpvv_duration
#define video_error mpvv_error
#define video_fps mpvv_fps
#define video_frame_rate mpvv_frame_rate
#define video_frame_under mpvv_frame_under
#define video_has_media mpvv_has_media
#define video_hdr mpvv_hdr
#define video_height mpvv_height
#define video_init mpvv_init
#define video_live mpvv_live
#define video_live_from mpvv_live_from
#define video_load mpvv_load
#define video_load_at mpvv_load_at
#define video_load_generation mpvv_load_generation
#define video_load_timed mpvv_load_timed
#define video_partial_plane mpvv_partial_plane
#define video_pause mpvv_pause
#define video_play mpvv_play
#define video_pump mpvv_pump
#define video_rate_supported mpvv_rate_supported
#define video_reported_time mpvv_reported_time
#define video_seek mpvv_seek
#define video_seek_now mpvv_seek_now
#define video_select_audio mpvv_select_audio
#define video_select_text mpvv_select_text
#define video_set_audio_delay mpvv_set_audio_delay
#define video_set_crop mpvv_set_crop
#define video_set_rate mpvv_set_rate
#define video_set_surface mpvv_set_surface
#define video_set_volume mpvv_set_volume
#define video_set_window mpvv_set_window
#define video_settling mpvv_settling
#define video_silent_ready mpvv_silent_ready
#define video_silent_start mpvv_silent_start
#define video_start_dropped mpvv_start_dropped
#define video_state mpvv_state
#define video_text_tracks mpvv_text_tracks
#define video_time mpvv_time
#define video_unload mpvv_unload
#define video_width mpvv_width
// clang-format on
#endif
