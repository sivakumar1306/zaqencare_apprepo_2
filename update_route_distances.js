const { createClient } = require('@supabase/supabase-js');
const fetch = require('node-fetch');

const SUPABASE_URL = 'https://asbfhxdomvclwsrekdxi.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImFzYmZoeGRvbXZjbHdzcmVrZHhpIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc1NDMyMjc5NSwiZXhwIjoyMDY5ODk4Nzk1fQ.iPXQg3KBXGXNlJwMzv5Novm0Qnc7Y5sPNE4RYxg3wqI';
const DIRECTIONS_API_KEY = 'AIzaSyAPwGDggxL83CNY95XqMpGiCIyxwP2skXo';

const supabase = createClient(SUPABASE_URL, SUPABASE_KEY);

async function getRouteDistance(startLat, startLng, endLat, endLng) {
    const url = `https://maps.googleapis.com/maps/api/directions/json?origin=${startLat},${startLng}&destination=${endLat},${endLng}&mode=driving&key=${DIRECTIONS_API_KEY}`;

    const res = await fetch(url);
    const data = await res.json();

    if (data.status !== 'OK' || !data.routes || data.routes.length === 0) {
        return { routeKm: null, durationMin: null, error: data.status };
    }

    const leg = data.routes[0].legs[0];
    const routeKm = +(leg.distance.value / 1000).toFixed(2);
    const durationMin = Math.round(leg.duration.value / 60);

    return { routeKm, durationMin, error: null };
}

async function main() {
    // Fetch all travel_logs for FLW employees with coordinates but no route_distance_km
    const { data: logs, error } = await supabase
        .from('travel_logs')
        .select('id, emp_id, start_lat, start_lng, end_lat, end_lng, route_distance_km')
        .not('start_lat', 'is', null)
        .not('start_lng', 'is', null)
        .not('end_lat', 'is', null)
        .not('end_lng', 'is', null)
        .is('route_distance_km', null)
        .gte('created_at', '2026-05-10T00:00:00+00:00')
        .lte('created_at', '2026-05-23T23:59:59+00:00');

    if (error) {
        console.error('❌ Failed to fetch travel logs:', error.message);
        return;
    }

    console.log(`📋 Found ${logs.length} travel logs with coordinates but no route distance\n`);

    let updated = 0, skipped = 0, failed = 0;

    for (const log of logs) {
        const { id, start_lat, start_lng, end_lat, end_lng } = log;

        // Skip if start === end (0.00 km straight distance cases)
        if (start_lat === end_lat && start_lng === end_lng) {
            console.log(`⏭️  ${id} — same start/end coords, skipping`);
            skipped++;
            continue;
        }

        const { routeKm, durationMin, error: apiError } = await getRouteDistance(
            start_lat, start_lng, end_lat, end_lng
        );

        if (apiError) {
            console.log(`❌ ${id} — API error: ${apiError}`);
            failed++;
            continue;
        }

        const { error: updateError } = await supabase
            .from('travel_logs')
            .update({ route_distance_km: routeKm, estimated_minutes: durationMin })
            .eq('id', id);

        if (updateError) {
            console.log(`❌ ${id} — DB update failed: ${updateError.message}`);
            failed++;
        } else {
            console.log(`✅ ${id} — ${routeKm} km, ${durationMin} min`);
            updated++;
        }

        // Small delay to respect API rate limits
        await new Promise(r => setTimeout(r, 150));
    }

    console.log(`\n📊 Summary:`);
    console.log(`   ✅ Updated  : ${updated}`);
    console.log(`   ⏭️  Skipped  : ${skipped}`);
    console.log(`   ❌ Failed   : ${failed}`);
    console.log(`   Total      : ${logs.length}`);
}

main();