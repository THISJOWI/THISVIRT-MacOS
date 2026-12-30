# Seamless windows

## Feasibility
A full VM display is one surface. Remote desktop streaming can transport a desktop or application session. Individual window streaming needs window identity, geometry, lifecycle and frame updates. True native integration additionally needs host window management and consistent focus, menus, clipboard and application activation.

## Proposed pipeline
A Windows user-session agent discovers installed applications, accepts launch requests and tracks top-level windows. Capture each eligible window through documented Windows capture APIs where supported. Send window IDs, geometry, scale, visibility and frame sequence numbers to the host. Handle minimized windows, dialogs and modal ownership explicitly.

The host creates NSWindow instances keyed by guest window ID. Metal renders decoded frames. IOSurface can share host-local surfaces between processes; it cannot directly expose a Windows guest GPU texture. Transfer requires capture, encoding or pixel transport, decoding and upload. Track damage where available and apply backpressure by dropping stale frames.

Forward focused keyboard and pointer events through the integration channel. Reconcile host moves with guest geometry using sequence numbers. Handle DPI conversion between guest pixels and macOS points, and test multiple displays. Add icons and launch integration after window tracking is reliable.

## Gates
Demonstrate one captured window, then multiple windows and dialogs, then input and DPI. Protected content, minimized windows, composited effects and elevated desktops may be unavailable. A remote session can change application behavior. No Parallels-equivalent integration is demonstrated.
