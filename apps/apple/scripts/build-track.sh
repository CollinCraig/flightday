# Source from the Apple root before resolving Swift packages. Never print private config values.
case "${TRACK:-public}" in
  public) TRACK=public; FD_CONFIGURATION=Release; FD_SWIFT_CONDITIONS= ;;
  house) TRACK=house; FD_CONFIGURATION=House; FD_SWIFT_CONDITIONS=FLIGHTDAY_HOUSE ;;
  *) echo 'TRACK must be public or house' >&2; return 2 ;;
esac
export TRACK
if [ -n "${CONFIGURATION:-}" ] && [ "$CONFIGURATION" != "$FD_CONFIGURATION" ]; then
  echo 'TRACK and CONFIGURATION disagree' >&2; return 2
fi
