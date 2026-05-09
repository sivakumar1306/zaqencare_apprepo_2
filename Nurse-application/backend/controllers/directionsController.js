const axios = require('axios');

exports.getDirections = async (req, res) => {
    try {
        const { origin, destination } = req.body;

        if (!origin || !destination) {
            return res.status(400).json({ error: "Origin and destination required" });
        }

        if (!process.env.DIRECTIONS_API_KEY) {
            console.error("DIRECTIONS_API_KEY is missing in environment variables");
            return res.status(500).json({ error: "Server configuration error" });
        }

        console.log(`🗺️  Fetching directions (Routes API v2) from ${origin.lat},${origin.lng} to ${destination.lat},${destination.lng}`);

        const requestBody = {
            origin: {
                location: {
                    latLng: {
                        latitude: origin.lat,
                        longitude: origin.lng
                    }
                }
            },
            destination: {
                location: {
                    latLng: {
                        latitude: destination.lat,
                        longitude: destination.lng
                    }
                }
            },
            travelMode: "DRIVE",
            routingPreference: "TRAFFIC_AWARE",
            computeAlternativeRoutes: false,
            languageCode: "en-US",
            units: "METRIC"
        };

        const headers = {
            'Content-Type': 'application/json',
            'X-Goog-Api-Key': process.env.DIRECTIONS_API_KEY,
            'X-Goog-FieldMask': 'routes.distanceMeters,routes.duration,routes.polyline.encodedPolyline'
        };

        console.log("=== GOOGLE ROUTES REQUEST ===");
        console.log(JSON.stringify(requestBody, null, 2));
        console.log("Headers:");
        console.log(headers);

        const response = await axios.post(
            "https://routes.googleapis.com/directions/v2:computeRoutes",
            requestBody,
            {
                headers: headers,
                timeout: 15000
            }
        );

        console.log("=== GOOGLE ROUTES RESPONSE ===");
        console.log(JSON.stringify(response.data, null, 2));

        if (!response.data || !response.data.routes || response.data.routes.length === 0) {
            console.error("Google Routes API Error: No routes found", response.data);
            return res.status(400).json({
                error: "Directions failed",
                status: "ZERO_RESULTS"
            });
        }

        const route = response.data.routes[0];

        // 1. Parse Distance: distanceMeters (int) -> "x.x km"
        const distanceMeters = route.distanceMeters || 0;
        const distanceKm = (distanceMeters / 1000).toFixed(1) + " km";

        // 2. Parse Duration: "240s" (string) -> "x mins"
        const durationStr = route.duration || "0s";
        const seconds = parseInt(durationStr.replace('s', '')) || 0;
        const mins = Math.round(seconds / 60);
        const durationDisplay = `${mins} mins`;

        // 3. Return consistent contract to Flutter
        res.json({
            polyline: route.polyline.encodedPolyline,
            distance: distanceKm,
            duration: durationDisplay,
        });

    } catch (err) {
        console.log("=== GOOGLE ROUTES ERROR ===");
        console.log(err.message);
        console.log(err.response?.data);
        console.log(err.stack);
        console.error("Server Error in getDirections:", err.response?.data || err.message);
        res.status(500).json({ 
            error: "Server error",
            details: err.response?.data?.error?.message || err.message
        });
    }
};
