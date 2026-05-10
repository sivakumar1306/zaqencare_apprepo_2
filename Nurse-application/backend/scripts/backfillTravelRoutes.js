require('dotenv').config({ path: require('path').join(__dirname, '../../.env') });

const axios = require('axios');
const { createClient } = require('@supabase/supabase-js');

const supabase = createClient(
    process.env.SUPABASE_URL,
    process.env.SUPABASE_SERVICE_ROLE_KEY
);

async function backfillTravelRoutes() {
    console.log('🚀 Starting travel route backfill...');

    const { data: rows, error } = await supabase
        .from('travel_logs')
        .select('id,start_lat,start_lng,end_lat,end_lng')
        .is('route_distance_km', null)
        .not('start_lat', 'is', null)
        .not('start_lng', 'is', null)
        .not('end_lat', 'is', null)
        .not('end_lng', 'is', null);

    if (error) {
        console.error('DB fetch error:', error);
        return;
    }

    console.log(`Found ${rows.length} rows`);

    let success = 0;
    let failed = 0;

    for (const row of rows) {
        try {
            console.log(`Processing ${row.id}`);

            const response = await axios.post(
                'http://localhost:3000/api/directions',
                {
                    origin: {
                        lat: Number(row.start_lat),
                        lng: Number(row.start_lng),
                    },
                    destination: {
                        lat: Number(row.end_lat),
                        lng: Number(row.end_lng),
                    },
                },
                { timeout: 20000 }
            );

            const route = response.data;

            if (!route || !route.distance || !route.duration) {
                console.log(`❌ No route for ${row.id}`);
                failed++;
                continue;
            }

            const km = parseFloat(route.distance.replace(' km', ''));
            const minutes = parseInt(route.duration.replace(' mins', ''));

            const { error: updateError } = await supabase
                .from('travel_logs')
                .update({
                    route_distance_km: km.toFixed(2),
                    estimated_minutes: minutes,
                })
                .eq('id', row.id);

            if (updateError) {
                console.error('Update error:', updateError);
                failed++;
            } else {
                console.log(`✅ ${km.toFixed(2)} km | ${minutes} min`);
                success++;
            }

            await new Promise((r) => setTimeout(r, 300)); // small throttle
        } catch (err) {
            console.error(`❌ Failed ${row.id}:`, err.message);
            failed++;
        }
    }

    console.log('----------------');
    console.log(`Success: ${success}`);
    console.log(`Failed: ${failed}`);
    console.log('Done.');
}

backfillTravelRoutes();