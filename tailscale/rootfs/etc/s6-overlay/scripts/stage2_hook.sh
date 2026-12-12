#!/command/with-contenv bashio
# shellcheck shell=bash
# ==============================================================================
# Home Assistant Community App: Tailscale
# S6 Overlay stage2 hook to customize services
# ==============================================================================

declare options
declare proxy funnel proxy_and_funnel_port
declare advertise_routes
declare -a routes=()
declare tags
declare taildrive_addons taildrive_config
declare share_service_name
declare log_level log_suppression
declare always_use_derp

readonly MAGIC_DNS_IPV4="100.100.100.100"
readonly MAGIC_DNS_IPV6="fd7a:115c:a1e0::53"
declare dns
declare invalid_dns_config
declare target
declare invalid_services_config

# Load app options, even deprecated one to upgrade
options=$(bashio::app.options)

# Upgrade configuration from 'proxy', 'funnel' and 'proxy_and_funnel_port' to 'share_homeassistant' and 'share_on_port'
# This step can be removed in a later version
proxy=$(bashio::jq "${options}" '.proxy | select(.!=null)')
funnel=$(bashio::jq "${options}" '.funnel | select(.!=null)')
proxy_and_funnel_port=$(bashio::jq "${options}" '.proxy_and_funnel_port | select(.!=null)')
# Upgrade to share_homeassistant
if bashio::var.true "${proxy}"; then
    if bashio::var.true "${funnel}"; then
        bashio::app.option 'share_homeassistant' 'funnel'
        bashio::log.info "Successfully migrated proxy and funnel options to share_homeassistant: funnel"
    else
        bashio::app.option 'share_homeassistant' 'serve'
        bashio::log.info "Successfully migrated proxy and funnel options to share_homeassistant: serve"
    fi
fi
# Upgrade to share_on_port
if bashio::var.has_value "${proxy_and_funnel_port}"; then
    bashio::try bashio::app.option 'share_on_port' "^${proxy_and_funnel_port}"
    if bashio::try.failed; then
        log-error-with-banner "The proxy_and_funnel_port option value '${proxy_and_funnel_port}' is invalid, proxy_and_funnel_port option is dropped, using default port."
    else
        bashio::log.info "Successfully migrated proxy_and_funnel_port option to share_on_port: ${proxy_and_funnel_port}"
    fi
fi
# Remove previous options
if bashio::var.has_value "${proxy}"; then
    bashio::log.info 'Removing deprecated proxy option'
    bashio::app.option 'proxy'
fi
if bashio::var.has_value "${funnel}"; then
    bashio::log.info 'Removing deprecated funnel option'
    bashio::app.option 'funnel'
fi
if bashio::var.has_value "${proxy_and_funnel_port}"; then
    bashio::log.info 'Removing deprecated proxy_and_funnel_port option'
    bashio::app.option 'proxy_and_funnel_port'
fi

# Rename changed options
tags=$(bashio::jq "${options}" '.tags | select(.!=null)')
if bashio::var.has_value "${tags}"; then
    bashio::try bashio::app.option 'advertise_tags' "^${tags}"
    if bashio::try.failed; then
        log-error-with-banner "The tags option value is invalid, tags option is dropped, using default no advertise_tags."
        log-error-with-banner "The invalid tags option value is: '${tags}'"
    else
        bashio::log.info "Successfully renamed tags option to advertise_tags"
    fi
    bashio::app.option 'tags'
fi

# Update changed options
taildrive_addons=$(bashio::jq "${options}" '.taildrive.addons | select(.!=null)')
if bashio::var.has_value "${taildrive_addons}"; then
    bashio::log.info 'Updating taildrive option to match new schema'
    taildrive_config=$(bashio::jq "${options}" '
        .taildrive
        | if has("addons") then .local_apps = .addons end | del(.addons)
        | if has("addon_configs") then .app_configs = .addon_configs end | del(.addon_configs)')
    bashio::app.option 'taildrive' "^${taildrive_config}"
fi

# Remove deprecated share_service_name option
share_service_name=$(bashio::jq "${options}" '.share_service_name | select(.!=null)')
if bashio::var.has_value "${share_service_name}"; then
    bashio::log.info 'Removing deprecated share_service_name option'
    bashio::app.option 'share_service_name'
fi

# Migrate advertise_routes option, replace "local_subnets" with the actual values
advertise_routes=$(bashio::jq "${options}" '.advertise_routes | select(.!=null)')
if bashio::var.has_value "${advertise_routes}" && \
    bashio::jq.has_value "${advertise_routes}" '.[] | select(.|test("^local_subnets$"))'
then
    bashio::log.info "Migrating advertise_routes option, replacing \"local_subnets\" with the actual values"
    if ! wait-for-local-network; then
        log-error-with-banner \
            "The local network is temporarily down, can't get local subnet information, can't migrate to actual values." \
            "You have to add the local subnets to the advertise_routes option manually."
        # Keep only user defined other subnets
        readarray -t routes < <(bashio::jq "${advertise_routes}" '.[] | select(.|test("^local_subnets$")|not)')
        # Save it
        advertise_routes=$(bashio::var.json_array "${routes[@]}")
        bashio::app.option 'advertise_routes' "^${advertise_routes}"
    else
        # Read local subnets
        readarray -t routes < <(subnet-routes local)
        if (( 0 == ${#routes[@]} )); then
            bashio::log.warning "There are no local subnets to add in place of \"local_subnets\"!"
        fi
        # Add user defined other subnets
        readarray -t -O "${#routes[@]}" routes < <(bashio::jq "${advertise_routes}" '.[] | select(.|test("^local_subnets$")|not)')
        # Save it
        advertise_routes=$(bashio::var.json_array "${routes[@]}")
        bashio::app.option 'advertise_routes' "^${advertise_routes}"
        # Reread to sanitize values, remove duplicates
        readarray -t routes < <(subnet-routes advertised)
        # Save it again
        advertise_routes=$(bashio::var.json_array "${routes[@]}")
        bashio::app.option 'advertise_routes' "^${advertise_routes}"
    fi
fi

# Migrate log_level to log_suppression
log_level=$(bashio::jq "${options}" '.log_level | select(.!=null)')
if bashio::var.has_value "${log_level}"; then
    if bashio::var.equals "${log_level}" 'debug' || \
        bashio::var.equals "${log_level}" 'trace'
    then
        log_suppression="false"
    else
        log_suppression="true"
    fi
    bashio::app.option 'log_suppression' "^${log_suppression}"
    bashio::log.info "Successfully migrated log_level option \"${log_level}\" to log_suppression \"${log_suppression}\""
    bashio::log.info 'Removing deprecated log_level option'
    bashio::app.option 'log_level'
fi

# Migrate always_use_derp to tweaks.always_use_derp
always_use_derp=$(bashio::jq "${options}" '.always_use_derp | select(.!=null)')
if bashio::var.has_value "${always_use_derp}"; then
    bashio::try bashio::app.option 'tweaks.always_use_derp' "^${always_use_derp}"
    if bashio::try.failed; then
        log-error-with-banner "The always_use_derp option migration failed, always_use_derp option '${always_use_derp}' is dropped, using default disabled."
    else
        bashio::log.info "Successfully migrated always_use_derp option to tweaks.always_use_derp"
    fi
    bashio::app.option 'always_use_derp'
fi

# Check DNS configuration
# This is identical with the check in init-magicdns-proxies/run
# This check is to modify the configuration to prevent the check in init-magicdns-proxies/run from stopping the app startup
invalid_dns_config="false"
messages=()
for dns in $(bashio::dns.locals); do
    if bashio::var.equals "${dns}" "dns://${MAGIC_DNS_IPV4}" || \
        bashio::var.equals "${dns}" "dns://${MAGIC_DNS_IPV6}"
    then
        log-error-with-banner \
            "Do not configure MagicDNS's IP address (${dns:6}) as DNS server under Settings -> System -> Network"
        invalid_dns_config="true"
    fi
done
if bashio::var.true "${invalid_dns_config}"; then
    log-error-with-banner \
        "Please check your configuration based on the app's documentation under the \"DNS\" section"

    log-error-with-banner \
        "Due to invalid networking DNS configuration, userspace_networking option will be enabled to disable MagicDNS"
    log-error-with-banner \
        "Refresh Home Assistant's UI (web page) to reflect the configuration change!"
    log-error-with-banner \
        "After the issue is fixed you can disable userspace_networking option again and restart the app"
    bashio::app.option 'userspace_networking' '^true'
fi

# Check exit node configuration
# This is identical with the check in post-tailscaled/run
# This check is to modify the configuration to prevent the check in post-tailscaled/run from stopping the app startup
if bashio::config.true "advertise_exit_node" && \
    bashio::config.has_value "exit_node"
then
    log-error-with-banner \
        "You can't advertise this device as an exit node and at the same time specify an exit node $(bashio::config "exit_node") to use."
    log-error-with-banner \
        "Please check your configuration based on the app's documentation under \"Option: advertise_exit_node\" and \"Option: exit_node\"."

    log-error-with-banner \
        "Due to invalid exit node configuration, exit_node option will be disabled"
    log-error-with-banner \
        "Refresh Home Assistant's UI (web page) to reflect the configuration change!"
    log-error-with-banner \
        "After the issue is fixed you can enable exit_node option again and restart the app"

    # Create persistent notification also
    attributes=$(bashio::var.json \
        title "Tailscale App" \
        message "$(printf "%s\n\n" \
            "**You can't advertise this device as an exit node and at the same time specify an exit node $(bashio::config "exit_node") to use.**" \
            "Please check your configuration based on the app's documentation under \"Option: advertise_exit_node\" and \"Option: exit_node\"." \
            "Due to invalid exit node configuration, \`exit_node\` option will be disabled." \
            "**Refresh Home Assistant's UI (web page) to reflect the configuration change!**" \
            "After the issue is fixed you can enable \`exit_node\` option again and restart the app.")")
    if ! api.core POST services/persistent_notification/create "${attributes}" > /dev/null; then
        log-error-with-banner \
            "Failed to create persistent notification"
    fi

    bashio::app.option 'exit_node'
fi

# Check IPv6 addresses in targets for services service
# This check is to disable services service to prevent it from stopping the app startup
invalid_services_config=false
messages=()
for target in $(bashio::config 'services' \
| jq -rcM '.target' \
| { grep -E '^[^:]*://\[[^]]*\]:\d*$' || true ;} \
| sed -nr 's/^[^:]*:\/\/\[([^]]*)\]:\d*$/\1/p')
do
    # This basically checks the IPv6 format
    if ! ip -6 route get "${target}"/128 &>/dev/null; then
        message="Invalid IPv6 address ${target} in services' target option"
        messages+=("**${message}!**")
        log-error-with-banner "${message}"
        invalid_services_config="true"
    fi
done
if bashio::var.true "${invalid_services_config}"; then
    log-error-with-banner \
        "Please check your configuration based on the app's documentation under \"Option: services\""

    log-error-with-banner \
        "Due to invalid target configuration, the services reconfiguration functionality will be disabled"
    log-error-with-banner \
        "After the issue is fixed you can restart the app"

    # Create persistent notification also
    attributes=$(bashio::var.json \
        title "Tailscale App" \
        message "$(printf "%s\n\n" \
            "${messages[@]}" \
            "Please check your configuration based on the app's documentation under \"Option: services\"." \
            "Due to invalid \`target\` configuration, the services reconfiguration functionality will be disabled". \
            "After the issue is fixed you can restart the app.")")
    if ! api.core POST services/persistent_notification/create "${attributes}" > /dev/null; then
        log-error-with-banner \
            "Failed to create persistent notification"
    fi

    rm /etc/s6-overlay/user-bundles.d/user/contents.d/services
    mv /etc/s6-overlay/s6-rc.d/share-homeassistant/dependencies.d/services /etc/s6-overlay/s6-rc.d/share-homeassistant/dependencies.d/post-tailscaled
fi

# MagicDNS related service dependencies:
#
#   user
#   |  ˅
#   |  magicdns-proxies-reconfigurator
#   ˅  ˅
#   magicdns-ingress-proxy
#   ˅
#   magicdns-proxies-configurator
#   ˅
#   post-tailscaled
#   ˅
#   tailscaled
#   ˅
#   magicdns-egress-proxy
#   ˅
#   init-magicdns-proxies
#
if bashio::config.true "userspace_networking"
then
    # Disable MagicDNS egress and ingress proxy related services when userspace_networking is enabled
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/magicdns-proxies-reconfigurator
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/magicdns-ingress-proxy
    rm /etc/s6-overlay/s6-rc.d/tailscaled/dependencies.d/magicdns-egress-proxy
elif bashio::config.false "accept_dns" || \
    bashio::config.has_value "exit_node"
then
    # Disable MagicDNS egress and ingress proxy reconfigurator when userspace_networking is disabled but exit_node is enabled or accept_dns is disabled
    # In these cases the proxy configuration is independent of Tailscale's DNS status
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/magicdns-proxies-reconfigurator
fi

# Disable protect-subnets service when userspace-networking is enabled or accepting routes is disabled
if bashio::config.true "userspace_networking" || \
    bashio::config.false "accept_routes";
then
    rm /etc/s6-overlay/s6-rc.d/post-tailscaled/dependencies.d/protect-subnets
fi

# Disable forwarding service when userspace-networking is enabled
if bashio::config.true "userspace_networking"; then
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/forwarding
fi

# Disable mss-clamping service when userspace-networking is enabled
if bashio::config.true "userspace_networking"; then
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/mss-clamping
fi

# Disable taildrop service when it has been explicitly disabled
if bashio::config.false 'taildrop'; then
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/taildrop
fi

# Disable share-homeassistant service when it has been explicitly disabled
if bashio::config.equals 'share_homeassistant' 'disabled'; then
    rm /etc/s6-overlay/user-bundles.d/user/contents.d/share-homeassistant
fi
