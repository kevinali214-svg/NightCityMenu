// Night City Menu: the one thing its Lua cannot ask the game for directly.
// The game's own look-at turns the player the way mouse input does: body, arms and weapon turn
// together, and walking is left alone.
public class NCMAim {
  public static func LookAt(player: ref<GameObject>, target: Vector4, duration: Float) -> Void {
    let request: AimRequest;
    request.duration = duration;
    request.adjustPitch = true;
    request.adjustYaw = true;
    request.endOnAimingStopped = false;
    request.endOnCameraInputApplied = false;
    request.endOnTargetReached = false;
    request.endOnTimeExceeded = true;
    request.precision = 0.01;
    request.easeIn = false;
    request.easeOut = false;
    request.checkRange = false;
    request.processAsInput = true;
    request.bodyPartsTracking = false;
    request.lookAtTarget = target;
    GameInstance.GetTargetingSystem(player.GetGame()).LookAt(player, request);
  }

  public static func Request(player: ref<GameObject>, request: AimRequest) -> Void {
    GameInstance.GetTargetingSystem(player.GetGame()).LookAt(player, request);
  }

  public static func Stop(player: ref<GameObject>) -> Void {
    GameInstance.GetTargetingSystem(player.GetGame()).BreakLookAt(player);
  }
}
