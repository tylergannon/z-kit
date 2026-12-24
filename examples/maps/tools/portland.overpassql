[out:json][timeout:90][bbox:45.5150,-122.6880,45.5300,-122.6660];
(
  way[highway];
  way[building];
  way[leisure~"^(park|garden|playground|pitch)$"];
  way[landuse~"^(grass|recreation_ground|village_green)$"];
  way[natural~"^(water|wood)$"];
  way[waterway=riverbank];
  relation[natural=water];
  relation[leisure=park];
  relation[building];
  way[railway~"^(tram|light_rail|rail)$"];
  nwr[amenity=cafe];
  nwr[shop=coffee];
  nwr[cuisine~"coffee"];
);
out body geom;
