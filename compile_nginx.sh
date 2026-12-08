#!/usr/bin/env bash
set -e

if [[ -z "$1" ]] || [[ -z "$2" ]] || [[ -z "$3" ]] || [[ -z "$4" ]] || [[ -z "$5" ]]; then
    echo "FATAL: Expected ARGS:"
    echo "1. os-version: 20.04"
    echo "2. nginx-version: 1.18.0"
    echo "3. passenger-version: 6.0.10"
    echo "4. release-version: 1.0.0"
    echo "5. architecture: amd64"
    echo ""
    echo "Usage Examples:"
    echo "./compile_nginx.sh 20.04 1.18.0 6.0.10 1.0.0 amd64"
    exit 22
fi

# NOTE: for OPENSSL_VERSION use latest patch of the major/minor installed on the OS
case $1 in
    16.04)
	OPERATING_SYSTEM_CODENAME=xenial
        OPENSSL_VERSION=1.0.2u
	;;
    18.04)
	OPERATING_SYSTEM_CODENAME=bionic
        OPENSSL_VERSION=1.1.1w
	;;
    20.04)
	OPERATING_SYSTEM_CODENAME=focal
        OPENSSL_VERSION=1.1.1w
	;;
    22.04)
	OPERATING_SYSTEM_CODENAME=jammy
        OPENSSL_VERSION=3.0.22
	;;
    24.04)
	OPERATING_SYSTEM_CODENAME=noble
        OPENSSL_VERSION=3.0.22
	;;
    26.04)
	OPERATING_SYSTEM_CODENAME=resolute
        OPENSSL_VERSION=3.5.10
	;;
    *)
	echo "Unknown operating system"
	exit 1
	;;
esac

case $5 in
    amd64|arm64)
        DOCKER_PLATFORM="linux/$5"
        ;;
    *)
	echo "Unknown architecture (expected amd64 or arm64)"
	exit 1
	;;
esac

INCLUDE_PASSENGER_ENTERPRISE=false
OUTPUT_DIRECTORY="output.passenger"
PASSENGER_EDITION="passenger"
PASSENGER_ENTERPRISE_LICENSE="passenger_enterprise/passenger-enterprise-license"
PASSENGER_ENTERPRISE_TARBALL="passenger_enterprise/passenger-enterprise-server-${3}.tar.gz"
if [[ -f "${PASSENGER_ENTERPRISE_LICENSE}" ]] && [[ -f "${PASSENGER_ENTERPRISE_TARBALL}" ]]; then
    INCLUDE_PASSENGER_ENTERPRISE=true
    OUTPUT_DIRECTORY="output.passenger_enterprise"
    PASSENGER_EDITION="passenger-enterprise"
fi

# create output build logs folder
mkdir -p $OUTPUT_DIRECTORY/build_logs
# define build log file
build_log_file="$OUTPUT_DIRECTORY/build_logs/build-ubuntu-$1-$5-nginx-$2-passenger-$3-release-$4.log"
# define the next tag (it includes the Passenger edition so that standard and Enterprise builds running at the same time don't share
# an image; extract_nginx.sh must use the same tag)
tag="cloud66-nginx:ubuntu-$1-$5-nginx-$2-$PASSENGER_EDITION-$3-release-$4"
# remove previous build
docker rmi --force $tag >/dev/null 2>&1
# build new version
docker build --rm --build-arg OPERATING_SYSTEM_VERSION=$1 --build-arg OPERATING_SYSTEM_CODENAME=$OPERATING_SYSTEM_CODENAME --build-arg OPERATING_SYSTEM_ARCHITECTURE=$5 --build-arg NGINX_VERSION=$2 --build-arg PASSENGER_VERSION=$3 --build-arg RELEASE_VERSION=$4 --build-arg INCLUDE_PASSENGER_ENTERPRISE=$INCLUDE_PASSENGER_ENTERPRISE --build-arg OPENSSL_VERSION=$OPENSSL_VERSION --tag $tag --platform "$DOCKER_PLATFORM" . >$build_log_file 2>&1
