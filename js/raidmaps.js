/* Somebody Pulled — calibrated raid map backgrounds for the live map.
   One entry per in-game map ID (uiMapID, shown by the Raid Logger's log check).
   corners = the map image's top-left (0,0) and bottom-right (1,1) in world coordinates, from
   /dump C_Map.GetWorldPosFromMapPos(<uiMapID>, {x=0,y=0}) and {x=1,y=1} typed in game.
   Until a map is listed here the live map draws a plain yard grid instead (positions are still exact).
   Map art © Blizzard Entertainment; used non-commercially with credit, per Blizzard's fan-site FAQ.

   Example:
   250: { name: "Upper Blackrock Spire", image: "maps/ubrs.jpg", width: 1002, height: 668,
          topLeft: { x: -7400.0, y: -1000.0 }, bottomRight: { x: -7700.0, y: -1450.0 } },
*/
window.SP_RAID_MAPS = {
};
