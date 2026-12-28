"""Build a loopback-only Tuliprox 3.4.0 profile. Never expose credentials to a TV or a log."""

import secrets
from pathlib import Path

import yaml


def write_profile(path, data):
    temp = path.with_suffix(".part")
    temp.write_text(
        yaml.safe_dump(data, allow_unicode=True, sort_keys=False), encoding="utf-8"
    )
    temp.replace(path)


def prepare(directory, inputs, port, *, shared=False, lab=False):
    directory = Path(directory)
    directory.mkdir(exist_ok=True, parents=True)
    password = secrets.token_hex(20)
    config = dict(
        api=dict(host="127.0.0.1", port=port),
        web_ui=dict(enabled=False),
        plugins=dict(enabled=False),
        update_on_boot=True,
        config_hot_reload=False,
        log=dict(sanitize_sensitive_info=True, log_active_user=False, log_level="warn"),
        user_access_control=True,
        custom_stream_response_enabled=False,
        connect_timeout_secs=4,
        process_parallel=False,
        storage_dir="./data",
        reverse_proxy=dict(
            rewrite_secret=secrets.token_hex(16),
            stream_history=dict(stream_history_enabled=True),
            qos_aggregation=dict(enabled=True, interval_secs=300),
        ),
        failover_groups=dict(
            match_by="epg_channel_id",
            match_as_ascii=False,
            policy="priority" if lab else "auto",
            epg_conflict="split",
            start=dict(timeout_secs=8, max_attempts=3),
            failover=dict(
                enabled=True,
                max_switches=3,
                max_switches_window_secs=120,
                same_source_retries=0,
                no_data_timeout_secs=3 if lab else 8,
                slow_source_pct=90,
                slow_source_secs=4 if lab else 15,
                max_outage_secs=12,
            ),
            circuit=dict(source_failures=2, cooldown_secs=60, cooldown_max_secs=900),
        ),
    )
    if shared:
        config["reverse_proxy"]["hls_cache"] = dict(
            cache_path="./segments",
            cache_bytes="256MB",
            cache_bytes_per_session="96MB",
            session_idle_timeout=90,
            max_segments_prefetch=3,
            origin_manifest_timeout_ms=5000,
            max_concurrent_segment_fetches_global=3,
            max_concurrent_segment_fetches_per_session=2,
        )
    write_profile(directory / "config.yml", config)
    write_profile(
        directory / "source.yml",
        dict(
            inputs=[
                dict(name="provider" + str(i), type="m3u", url=url)
                for i, url in enumerate(inputs)
            ],
            sources=[
                dict(
                    inputs=["provider" + str(i) for i in range(len(inputs))],
                    targets=[
                        dict(
                            name="ghostlive",
                            filter='Title ~ ".*"',
                            output=[dict(type="m3u", filename="channels.m3u")],
                            options=dict(
                                failover_groups=dict(enabled=True),
                                share_live_streams=dict(hls=shared),
                            ),
                        )
                    ],
                )
            ],
        ),
    )
    write_profile(
        directory / "api-proxy.yml",
        dict(
            server=[
                dict(
                    name="default",
                    protocol="http",
                    host="127.0.0.1",
                    port=str(port),
                    timezone="Asia/Shanghai",
                    message="Live",
                )
            ],
            user=[
                dict(
                    target="ghostlive",
                    credentials=[
                        dict(
                            username="viewer",
                            password=password,
                            proxy="reverse",
                            server="default",
                            max_connections=4,
                            status="Active",
                        )
                    ],
                )
            ],
        ),
    )
    return f"http://127.0.0.1:{port}/get.php?username=viewer&password={password}&type=m3u_plus"
