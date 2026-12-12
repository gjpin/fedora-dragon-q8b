# shellcheck shell=sh
# Environment for a user-installed Qualcomm QAIRT/QNN SDK on Dragon Q8B.
QNN_PACKAGED_CONF=/usr/lib/dragon-q8b/qnn.conf
QNN_LOCAL_CONF=/etc/dragon-q8b/qnn.conf
if [ -r "$QNN_PACKAGED_CONF" ]; then
    # shellcheck disable=SC1090
    . "$QNN_PACKAGED_CONF"
fi
if [ -r "$QNN_LOCAL_CONF" ]; then
    # shellcheck disable=SC1090
    . "$QNN_LOCAL_CONF"
fi
if [ -d /opt/qualcomm/qairt/current ]; then
    export QNN_SDK_ROOT=/opt/qualcomm/qairt/current
    export QAIRT_SDK_ROOT=/opt/qualcomm/qairt/current
    export QNN_TARGET="${QAIRT_TARGET:-aarch64-oe-linux-gcc11.2}"
    export QNN_DSP_ARCH="${QAIRT_DSP_ARCH:-68}"
    export PATH="${QNN_SDK_ROOT}/bin/${QNN_TARGET}:${PATH}"
    # FastRPC serves the DSP's file requests from the client process. It reads
    # DSP_LIBRARY_PATH when that is set (even to nothing) and
    # ADSP_LIBRARY_PATH otherwise, then appends the board's own DSP
    # directories (dragon-q8b-fastrpc), so only the QNN skel directory is
    # added, to whichever variable is in use.
    qnn_skel_dir="${QNN_SDK_ROOT}/lib/hexagon-v${QNN_DSP_ARCH}/unsigned"
    case ";${ADSP_LIBRARY_PATH:-};" in
        *";${qnn_skel_dir};"*) ;;
        *) export ADSP_LIBRARY_PATH="${qnn_skel_dir}${ADSP_LIBRARY_PATH:+;${ADSP_LIBRARY_PATH}}" ;;
    esac
    if [ -n "${DSP_LIBRARY_PATH+set}" ]; then
        case ";${DSP_LIBRARY_PATH};" in
            *";${qnn_skel_dir};"*) ;;
            *) export DSP_LIBRARY_PATH="${qnn_skel_dir}${DSP_LIBRARY_PATH:+;${DSP_LIBRARY_PATH}}" ;;
        esac
    fi
    unset qnn_skel_dir
    # The SDK's host libraries are deliberately not on the system-wide library
    # path. Run SDK programs with: dragon-q8b-qnn exec PROGRAM [ARGS...]
fi
