/** Cloud Functions: Places proxies. */
import { defineSecret } from 'firebase-functions/params';
import { HttpsError, onCall } from 'firebase-functions/v2/https';

const googlePlacesApiKey = defineSecret('GOOGLE_PLACES_API_KEY');
const placesBaseUrl = 'https://places.googleapis.com/v1';
const maxRadiusMeters = 30000;

function requireRequest(request: any) {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Sign-in is required.');
  }
  if (!request.app) {
    throw new HttpsError(
      'failed-precondition',
      'App verification is required.'
    );
  }
  return request.data ?? {};
}

function coordinates(data: any) {
  const latitude = Number(data.latitude);
  const longitude = Number(data.longitude);
  if (
    !Number.isFinite(latitude) ||
    latitude < -90 ||
    latitude > 90 ||
    !Number.isFinite(longitude) ||
    longitude < -180 ||
    longitude > 180
  ) {
    throw new HttpsError('invalid-argument', 'Valid latitude and longitude are required.');
  }
  return { latitude, longitude };
}

function placeType(value: any) {
  if (value !== 'hospital' && value !== 'pharmacy') {
    throw new HttpsError('invalid-argument', 'Unsupported place type.');
  }
  return value;
}

async function placesRequest(path: string, body: unknown, fieldMask: string) {
  const response = await fetch(`${placesBaseUrl}/${path}`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'X-Goog-Api-Key': googlePlacesApiKey.value(),
      'X-Goog-FieldMask': fieldMask,
    },
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    throw new HttpsError('internal', `Places request failed with status ${response.status}.`);
  }
  return (await response.json());
}

export const placesAutocomplete = onCall(
  { region: 'us-central1', enforceAppCheck: true, secrets: [googlePlacesApiKey] },
  async (request) => {
    const data = requireRequest(request);
    const input = typeof data.input === 'string' ? data.input.trim() : '';
    if (input.length < 2 || input.length > 120) {
      throw new HttpsError('invalid-argument', 'Search text must be 2 to 120 characters.');
    }
    const center = coordinates(data);
    const result = await placesRequest(
      'places:autocomplete',
      {
        input,
        includedRegionCodes: ['bd'],
        locationBias: { circle: { center, radius: maxRadiusMeters } },
      },
      'suggestions.placePrediction.placeId,suggestions.placePrediction.text.text'
    );
    return result;
  }
);

export const placeDetails = onCall(
  { region: 'us-central1', enforceAppCheck: true, secrets: [googlePlacesApiKey] },
  async (request) => {
    const data = requireRequest(request);
    const placeId = typeof data.placeId === 'string' ? data.placeId.trim() : '';
    if (!placeId || placeId.length > 200) {
      throw new HttpsError('invalid-argument', 'A valid place ID is required.');
    }
    const response = await fetch(
      `${placesBaseUrl}/places/${encodeURIComponent(placeId)}`,
      {
        headers: {
          'X-Goog-Api-Key': googlePlacesApiKey.value(),
          'X-Goog-FieldMask':
            'id,displayName,formattedAddress,location,currentOpeningHours,types',
        },
      }
    );
    if (!response.ok) {
      throw new HttpsError('internal', `Place details request failed with status ${response.status}.`);
    }
    return (await response.json());
  }
);

export const nearbyPlaces = onCall(
  { region: 'us-central1', enforceAppCheck: true, secrets: [googlePlacesApiKey] },
  async (request) => {
    const data = requireRequest(request);
    const center = coordinates(data);
    const type = placeType(data.type);
    const result = await placesRequest(
      'places:searchNearby',
      {
        includedTypes: [type],
        maxResultCount: 20,
        rankPreference: 'DISTANCE',
        locationRestriction: { circle: { center, radius: maxRadiusMeters } },
      },
      'places.id,places.displayName,places.formattedAddress,places.location,places.currentOpeningHours,places.types'
    );
    return result;
  }
);
