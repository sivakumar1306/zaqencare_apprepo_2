const { createClient } = require('@supabase/supabase-js');
const fetch = require('node-fetch');

const SUPABASE_URL = 'https://asbfhxdomvclwsrekdxi.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImFzYmZoeGRvbXZjbHdzcmVrZHhpIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc1NDMyMjc5NSwiZXhwIjoyMDY5ODk4Nzk1fQ.iPXQg3KBXGXNlJwMzv5Novm0Qnc7Y5sPNE4RYxg3wqI';
const DIRECTIONS_API_KEY = 'AIzaSyAPwGDggxL83CNY95XqMpGiCIyxwP2skXo';

const supabase = createClient(SUPABASE_URL, SUPABASE_KEY);

const EMP_IDS = [24, 50, 43, 16, 47, 40, 55, 39, 1, 33, 45, 62, 64, 174, 185, 361, 374, 388, 1002, 1003];

async function getRouteDistance(startLat, startLng, endLat, endLng) {
    const url = `https://maps.googleapis.com/maps/api/directions/json?origin=${startLat},${startLng}&destination=${endLat},${endLng}&mode=driving&key=${DIRECTIONS_API_KEY}`;
    const res = await fetch(url);
    const data = await res.json();

    if (data.status !== 'OK' || !data.routes?.length) {
        return { routeKm: null, durationMin: null, error: data.status };
    }

    const leg = data.routes[0].legs[0];
    return {
        routeKm: +(leg.distance.value / 1000).toFixed(2),
        durationMin: Math.round(leg.duration.value / 60),
        error: null
    };
}

async function main() {
    // Fetch all child slots with client coordinates for these employees
    const { data: slots, error } = await supabase
        .from('shift')
        .select(`
      shift_id,
      emp_id,
      date,
      shift_start_time,
      parent_block_id,
      shift_status,
      client_id,
      client_final!shift_client_final_fkey(latitude, longitude, first_name, last_name)
    `)
        .in('emp_id', EMP_IDS)
        .gte('date', '2026-05-10')
        .lte('date', '2026-05-23')
        .not('parent_block_id', 'is', null)
        .not('client_id', 'is', null)
        .not('shift_status', 'in', '("Deleted","Vacant")')
        .order('emp_id')
        .order('date')
        .order('shift_start_time');

    if (error) {
        console.error('❌ Failed to fetch slots:', error.message);
        return;
    }

    // Filter only slots that have client coordinates
    const validSlots = slots.filter(s =>
        s.client_final?.latitude != null && s.client_final?.longitude != null
    );

    console.log(`📋 Total child slots fetched: ${slots.length}`);
    console.log(`📍 Slots with valid coordinates: ${validSlots.length}`);
    console.log(`⏭️  Slots skipped (no coords): ${slots.length - validSlots.length}\n`);

    // Group by emp_id + date
    const grouped = {};
    for (const slot of validSlots) {
        const key = `${slot.emp_id}_${slot.date}`;
        if (!grouped[key]) grouped[key] = [];
        grouped[key].push(slot);
    }

    let updated = 0, skipped = 0, failed = 0;
    const summary = {}; // emp_id -> total_km

    for (const [key, daySlots] of Object.entries(grouped)) {
        // Sort by shift_start_time within the day
        daySlots.sort((a, b) => {
            const ta = new Date(a.shift_start_time).getTime();
            const tb = new Date(b.shift_start_time).getTime();
            return ta - tb;
        });

        const empId = daySlots[0].emp_id;
        if (!summary[empId]) summary[empId] = { km: 0, trips: 0 };

        // Calculate route between consecutive client slots
        for (let i = 0; i < daySlots.length - 1; i++) {
            const from = daySlots[i];
            const to = daySlots[i + 1];

            const fromLat = from.client_final.latitude;
            const fromLng = from.client_final.longitude;
            const toLat = to.client_final.latitude;
            const toLng = to.client_final.longitude;

            // Skip if same location
            if (fromLat === toLat && fromLng === toLng) {
                console.log(`⏭️  emp ${empId} | ${from.date} | shift ${from.shift_id}→${to.shift_id} — same location, skipping`);
                skipped++;
                continue;
            }

            const { routeKm, durationMin, error: apiError } = await getRouteDistance(
                fromLat, fromLng, toLat, toLng
            );

            if (apiError) {
                console.log(`❌ emp ${empId} | ${from.date} | shift ${from.shift_id}→${to.shift_id} — API error: ${apiError}`);
                failed++;
                continue;
            }

            // Insert into travel_logs
            const { error: insertError } = await supabase
                .from('travel_logs')
                .upsert({
                    emp_id: empId,
                    from_shift_id: from.shift_id,
                    to_shift_id: to.shift_id,
                    start_lat: fromLat,
                    start_lng: fromLng,
                    end_lat: toLat,
                    end_lng: toLng,
                    straight_distance_km: null,
                    route_distance_km: routeKm,
                    estimated_minutes: durationMin,
                }, { onConflict: 'from_shift_id,to_shift_id' });

            if (insertError) {
                console.log(`❌ emp ${empId} | DB insert failed: ${insertError.message}`);
                failed++;
            } else {
                console.log(`✅ emp ${empId} | ${from.date} | ${from.shift_id}→${to.shift_id} — ${routeKm} km, ${durationMin} min`);
                summary[empId].km += routeKm;
                summary[empId].trips++;
                updated++;
            }

            await new Promise(r => setTimeout(r, 150));
        }
    }

    console.log(`\n📊 Summary by Employee:`);
    for (const [empId, data] of Object.entries(summary)) {
        console.log(`   emp ${empId}: ${data.trips} trips, ${data.km.toFixed(2)} km`);
    }

    console.log(`\n✅ Inserted/Updated : ${updated}`);
    console.log(`⏭️  Skipped          : ${skipped}`);
    console.log(`❌ Failed           : ${failed}`);
}

main();