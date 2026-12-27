module Shipline.Worker.Main

open System
open Fable.Core
open Fable.Core.JsInterop
open Shipline.Worker.Core
open Shipline.Worker.Core.Shipments
open Shipline.Worker.D1

type Headers =
    abstract set: name: string * value: string -> unit
    abstract get: name: string -> string option

type Request =
    abstract url: string
    abstract method: string
    abstract headers: Headers
    abstract text: unit -> JS.Promise<string>

type Response =
    interface
    end

type VersionMetadata =
    abstract id: string

type Env =
    [<Emit("$0.CF_VERSION_METADATA")>]
    abstract versionMetadata: VersionMetadata option

    [<Emit("$0.DB")>]
    abstract db: Database

    [<Emit("$0.SHIPLINE_API_TOKEN")>]
    abstract apiToken: string option

    [<Emit("$0.APNS_KEY_P8")>]
    abstract apnsKey: string option

    [<Emit("$0.APNS_KEY_ID")>]
    abstract apnsKeyId: string option

    [<Emit("$0.APNS_TEAM_ID")>]
    abstract apnsTeamId: string option

    [<Emit("$0.APNS_ORIGIN")>]
    abstract apnsOrigin: string option

    [<Emit("$0.ERROR_TRACKING_HOST")>]
    abstract errorTrackingHost: string option

    [<Emit("$0.ERROR_TRACKING_KEY")>]
    abstract errorTrackingKey: string option

    [<Emit("$0.ALERTS_URL")>]
    abstract alertsUrl: string option

    [<Emit("$0.ALERTS_HEARTBEAT_TOKEN")>]
    abstract alertsHeartbeatToken: string option

[<Emit("new URL($0).pathname")>]
let private pathname (url: string) : string = jsNative

[<Emit("new URL($0).searchParams.get($1)")>]
let private queryParam (url: string) (name: string) : string option = jsNative

[<Emit("Math.floor(Date.now() / 1000)")>]
let private nowSeconds () : int = jsNative

[<Emit("new Date().toISOString().replace(/\\.\\d{3}Z$/, 'Z')")>]
let private nowIsoUtc () : string = jsNative

[<Emit("crypto.randomUUID()")>]
let private newId () : string = jsNative

[<Emit("new Headers()")>]
let private createHeaders () : Headers = jsNative

[<Emit("new Response($0, $1)")>]
let private createResponse (body: objnull) (init: obj) : Response = jsNative

let private toResponse (withBody: bool) (reply: Reply.Reply) : Response =
    let headers = createHeaders ()
    reply.Headers |> List.iter (fun (name, value) -> headers.set (name, value))

    let body: objnull =
        match reply.Body with
        | Some text when withBody -> box text
        | _ -> null

    createResponse body (createObj [ "status" ==> reply.Status; "headers" ==> headers ])

let private nullable (value: 'a option) : objnull =
    match value with
    | Some v -> box v
    | None -> null

let private text (row: objnull) (name: string) : string option =
    let value: objnull =
        match row with
        | null -> null
        | present -> present?(name)
    if isNull value then None else Some(string value)

let private required (row: objnull) (name: string) : string =
    text row name |> Option.defaultValue ""

let private await (promise: JS.Promise<'a>) = Async.AwaitPromise promise

let private shipmentsSql =
    """SELECT id, carrier, tracking_number, merchant, order_url, label, status, source,
       estimated_delivery, estimated_window_start, estimated_window_end,
       created_at, updated_at, archived_at, last_error,
       destination, destination_city, destination_manual, order_id,
       pickup_room, pickup_location, pickup_pin, pickup_ready_at,
       EXISTS (SELECT 1 FROM delivery_photos p WHERE p.shipment_id = shipments.id) AS has_delivery_photo,
       strftime('%Y-%m-%dT%H:%M:%SZ', next_poll_at, 'unixepoch') AS next_poll_at,
       strftime('%Y-%m-%dT%H:%M:%SZ', last_polled_at, 'unixepoch') AS last_polled_at
       FROM shipments WHERE (?1 IS NULL OR id = ?1) ORDER BY created_at DESC, id"""

let private pendingOrdersSql =
    """SELECT id, merchant, order_id, label, estimated_delivery,
       destination, destination_manual, order_url, ordered_at,
       created_at, updated_at, archived_at
       FROM pending_orders WHERE (?1 IS NULL OR id = ?1) ORDER BY created_at DESC, id"""

let private pendingOrderItemsSql =
    """SELECT order_row_id, title, image_url FROM pending_order_items WHERE (?1 IS NULL OR order_row_id = ?1) ORDER BY rowid"""

let private eventsSql =
    """SELECT shipment_id, occurred_at, status, description, location FROM tracking_events
       WHERE (?1 IS NULL OR shipment_id = ?1) ORDER BY occurred_at DESC"""

let private itemsSql =
    """SELECT shipment_id, title, image_url FROM shipment_items WHERE (?1 IS NULL OR shipment_id = ?1) ORDER BY rowid"""

let private ordersSql =
    """SELECT shipment_id, order_id FROM shipment_orders WHERE (?1 IS NULL OR shipment_id = ?1) ORDER BY rowid"""

let private insertOrder (db: Database) (shipmentId: string) (orderId: string option) =
    orderId
    |> Option.toList
    |> List.map (fun order -> db.prepare("INSERT OR IGNORE INTO shipment_orders (shipment_id, order_id) VALUES (?1, ?2)").bind(box shipmentId, box order))

let private shareOrderDestination (db: Database) (orderId: string option) =
    orderId
    |> Option.toList
    |> List.map (fun order ->
        db
            .prepare(
                """UPDATE shipments SET destination = (
                     SELECT MIN(box.destination) FROM shipments box
                     WHERE box.destination IS NOT NULL
                       AND (lower(box.order_id) = lower(?1) OR EXISTS (SELECT 1 FROM shipment_orders o WHERE o.shipment_id = box.id AND lower(o.order_id) = lower(?1)))
                       AND (box.merchant IS NULL OR shipments.merchant IS NULL OR lower(box.merchant) = lower(shipments.merchant))
                     HAVING COUNT(DISTINCT box.destination) = 1)
                   WHERE destination IS NULL AND destination_manual = 0
                     AND (lower(order_id) = lower(?1) OR EXISTS (SELECT 1 FROM shipment_orders o WHERE o.shipment_id = shipments.id AND lower(o.order_id) = lower(?1)))"""
            )
            .bind(box order))

let private insertItems (db: Database) (shipmentId: string) (items: Item list) =
    items
    |> List.map (fun item ->
        db
            .prepare(
                """INSERT INTO shipment_items (shipment_id, title, image_url) VALUES (?1, ?2, ?3)
                   ON CONFLICT (shipment_id, title) DO UPDATE SET image_url = COALESCE(excluded.image_url, image_url)"""
            )
            .bind(box shipmentId, box item.Title, nullable item.ImageUrl))

let private insertPendingItems (db: Database) (orderRowId: string) (items: Item list) =
    items
    |> List.map (fun item ->
        db
            .prepare(
                """INSERT INTO pending_order_items (order_row_id, title, image_url) VALUES (?1, ?2, ?3)
                   ON CONFLICT (order_row_id, title) DO UPDATE SET image_url = COALESCE(excluded.image_url, image_url)"""
            )
            .bind(box orderRowId, box item.Title, nullable item.ImageUrl))

let private loadShipments (db: Database) (onlyId: string option) : Async<StoredShipment list> =
    async {
        let! shipments = db.prepare(shipmentsSql).bind([| nullable onlyId |]).all () |> await
        let! events = db.prepare(eventsSql).bind([| nullable onlyId |]).all () |> await
        let! items = db.prepare(itemsSql).bind([| nullable onlyId |]).all () |> await
        let! orders = db.prepare(ordersSql).bind([| nullable onlyId |]).all () |> await
        let! pendingOrders = db.prepare(pendingOrdersSql).bind([| nullable onlyId |]).all () |> await
        let! pendingItems = db.prepare(pendingOrderItemsSql).bind([| nullable onlyId |]).all () |> await
        let ordersByShipment =
            orders.results
            |> List.ofArray
            |> List.groupBy (fun row -> required row "shipment_id")
            |> Map.ofList
        let itemsByShipment =
            items.results
            |> List.ofArray
            |> List.groupBy (fun row -> required row "shipment_id")
            |> Map.ofList
        let byShipment =
            events.results
            |> List.ofArray
            |> List.groupBy (fun row -> required row "shipment_id")
            |> Map.ofList
        let itemsByPending =
            pendingItems.results
            |> List.ofArray
            |> List.groupBy (fun row -> required row "order_row_id")
            |> Map.ofList
        let tracked =
            shipments.results
            |> List.ofArray
            |> List.map (fun row ->
                let id = required row "id"
                { Id = id
                  Tracking = StoredTracking.Tracked(required row "carrier", required row "tracking_number")
                  Merchant = text row "merchant"
                  OrderUrl = text row "order_url"
                  Label = text row "label"
                  Status = required row "status"
                  Source = required row "source"
                  EstimatedDelivery = text row "estimated_delivery"
                  EstimatedWindow =
                    match text row "estimated_window_start", text row "estimated_window_end" with
                    | Some start, Some finish -> Some { Start = start; End = finish }
                    | _ -> None
                  CreatedAt = required row "created_at"
                  UpdatedAt = required row "updated_at"
                  NextPollAt = text row "next_poll_at"
                  LastPolledAt = text row "last_polled_at"
                  LastError = text row "last_error"
                  ArchivedAt = text row "archived_at"
                  Destination = text row "destination"
                  DestinationCity = text row "destination_city"
                  DestinationManual = text row "destination_manual" = Some "1"
                  OrderId = text row "order_id"
                  OrderIds =
                    ordersByShipment.TryFind id
                    |> Option.defaultValue []
                    |> List.map (fun order -> required order "order_id")
                  Items =
                    itemsByShipment.TryFind id
                    |> Option.defaultValue []
                    |> List.map (fun item -> { Title = required item "title"; ImageUrl = text item "image_url" })
                  Pickup =
                    match text row "pickup_room", text row "pickup_ready_at" with
                    | Some room, Some readyAt ->
                        Some
                            { Room = room
                              Location = text row "pickup_location"
                              Pin = text row "pickup_pin"
                              ReadyAt = readyAt }
                    | _ -> None
                  HasDeliveryPhoto = text row "has_delivery_photo" = Some "1"
                  Events =
                    byShipment.TryFind id
                    |> Option.defaultValue []
                    |> List.map (fun e ->
                        { OccurredAt = required e "occurred_at"
                          Status = required e "status"
                          Summary = required e "description"
                          Location = text e "location" }) })
        let pending =
            pendingOrders.results
            |> List.ofArray
            |> List.map (fun row ->
                let id = required row "id"
                let orderId = text row "order_id"
                { Id = id
                  Tracking = StoredTracking.Pending
                  Merchant = text row "merchant"
                  OrderUrl = text row "order_url"
                  Label = text row "label"
                  Status = statusName Tracking.Ordered
                  Source = "order"
                  EstimatedDelivery = text row "estimated_delivery"
                  EstimatedWindow = None
                  CreatedAt = required row "created_at"
                  UpdatedAt = required row "updated_at"
                  NextPollAt = None
                  LastPolledAt = None
                  LastError = None
                  ArchivedAt = text row "archived_at"
                  Destination = text row "destination"
                  DestinationCity = None
                  DestinationManual = text row "destination_manual" = Some "1"
                  OrderId = orderId
                  OrderIds = orderId |> Option.toList
                  Items =
                    itemsByPending.TryFind id
                    |> Option.defaultValue []
                    |> List.map (fun item -> { Title = required item "title"; ImageUrl = text item "image_url" })
                  Pickup = None
                  HasDeliveryPhoto = false
                  Events =
                    [ { OccurredAt = required row "ordered_at"
                        Status = statusName Tracking.Ordered
                        Summary = "Order confirmed"
                        Location = None } ] })
        return
            (tracked @ pending)
            |> List.sortWith (fun a b ->
                match String.CompareOrdinal(b.CreatedAt, a.CreatedAt) with
                | 0 -> String.CompareOrdinal(a.Id, b.Id)
                | cmp -> cmp)
    }

let private listShipments (db: Database) =
    async {
        let! shipments = loadShipments db None
        return Reply.json 200 (Json.JObject [ "shipments", Json.JArray(List.map shipmentJson shipments) ] |> Json.serialize)
    }

let private renameOrderEntry (db: Database) (carrier: Carrier) (trackingNumber: string) (orderId: string option) =
    match carrier, orderId with
    | Carrier.Amazon, Some order when order <> trackingNumber ->
        [ db
              .prepare(
                  """UPDATE shipments SET tracking_number = ?1
                     WHERE carrier = 'amazon' AND tracking_number = ?2
                       AND NOT EXISTS (SELECT 1 FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?1)"""
              )
              .bind(box trackingNumber, box order) ]
    | _ -> []

let private absorbOrderEntry (db: Database) (shipmentId: string) (trackingNumber: string) (orderId: string option) =
    match orderId with
    | Some order when order <> trackingNumber ->
        [ db
              .prepare(
                  """INSERT OR IGNORE INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                     SELECT ?1, t.occurred_at, t.status, t.description, t.location, t.origin
                     FROM shipments entry
                     JOIN tracking_events t ON t.shipment_id = entry.id
                     WHERE entry.carrier = 'amazon' AND entry.tracking_number = ?2 AND entry.id <> ?1
                       AND (t.origin = 'pickup' OR NOT EXISTS (
                         SELECT 1 FROM tracking_events existing WHERE existing.shipment_id = ?1 AND existing.origin = 'carrier'))"""
              )
              .bind(box shipmentId, box order)
          db
              .prepare(
                  """INSERT OR IGNORE INTO shipment_items (shipment_id, title, image_url)
                     SELECT ?1, i.title, i.image_url
                     FROM shipments entry
                     JOIN shipment_items i ON i.shipment_id = entry.id
                     WHERE entry.carrier = 'amazon' AND entry.tracking_number = ?2 AND entry.id <> ?1"""
              )
              .bind(box shipmentId, box order)
          db
              .prepare(
                  """INSERT OR IGNORE INTO shipment_orders (shipment_id, order_id)
                     SELECT ?1, o.order_id
                     FROM shipments entry
                     JOIN shipment_orders o ON o.shipment_id = entry.id
                     WHERE entry.carrier = 'amazon' AND entry.tracking_number = ?2 AND entry.id <> ?1"""
              )
              .bind(box shipmentId, box order)
          db
              .prepare(
                  """UPDATE shipments SET
                       destination = CASE WHEN destination_manual = 1 THEN destination
                                     ELSE COALESCE(destination, (SELECT destination FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)) END,
                       pickup_room = COALESCE(pickup_room, (SELECT pickup_room FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)),
                       pickup_location = COALESCE(pickup_location, (SELECT pickup_location FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)),
                       pickup_pin = COALESCE(pickup_pin, (SELECT pickup_pin FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)),
                       pickup_ready_at = COALESCE(pickup_ready_at, (SELECT pickup_ready_at FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)),
                       status = CASE WHEN pickup_ready_at IS NULL
                                      AND (SELECT pickup_ready_at FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1) IS NOT NULL
                                     THEN 'ReadyForPickup' ELSE status END,
                       next_poll_at = CASE WHEN pickup_ready_at IS NULL
                                            AND (SELECT pickup_ready_at FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1) IS NOT NULL
                                           THEN NULL ELSE next_poll_at END
                     WHERE id = ?1
                       AND EXISTS (SELECT 1 FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1)"""
              )
              .bind(box shipmentId, box order)
          db
              .prepare("DELETE FROM shipments WHERE carrier = 'amazon' AND tracking_number = ?2 AND id <> ?1")
              .bind(box shipmentId, box order) ]
    | _ -> []

let private absorbPendingOrder (db: Database) (shipmentId: string) (orderId: string option) (merchant: string option) =
    match orderId with
    | Some order ->
        [ db
              .prepare(
                  """INSERT INTO shipment_items (shipment_id, title, image_url)
                     SELECT ?1, i.title, i.image_url
                     FROM pending_orders p
                     JOIN pending_order_items i ON i.order_row_id = p.id
                     WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3))
                     ON CONFLICT (shipment_id, title) DO UPDATE SET image_url = COALESCE(shipment_items.image_url, excluded.image_url)"""
              )
              .bind(box shipmentId, box order, nullable merchant)
          db
              .prepare(
                  """INSERT OR IGNORE INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                     SELECT ?1, p.ordered_at, 'Ordered', 'Order confirmed', NULL, 'order'
                     FROM pending_orders p
                     WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3))"""
              )
              .bind(box shipmentId, box order, nullable merchant)
          db
              .prepare(
                  """UPDATE shipments SET
                       merchant = COALESCE(merchant, (SELECT p.merchant FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.merchant IS NOT NULL ORDER BY p.created_at DESC, p.id LIMIT 1)),
                       order_url = COALESCE(order_url, (SELECT p.order_url FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.order_url IS NOT NULL ORDER BY p.created_at DESC, p.id LIMIT 1)),
                       label = COALESCE(label, (SELECT p.label FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.label IS NOT NULL ORDER BY p.created_at DESC, p.id LIMIT 1)),
                       estimated_delivery = COALESCE(estimated_delivery, (SELECT p.estimated_delivery FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.estimated_delivery IS NOT NULL ORDER BY p.created_at DESC, p.id LIMIT 1)),
                       destination = CASE
                         WHEN destination_manual = 1 THEN destination
                         WHEN EXISTS (SELECT 1 FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.destination_manual = 1)
                           THEN (SELECT p.destination FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.destination_manual = 1 ORDER BY p.created_at DESC, p.id LIMIT 1)
                         ELSE COALESCE(destination, (SELECT p.destination FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.destination IS NOT NULL ORDER BY p.created_at DESC, p.id LIMIT 1))
                       END,
                       destination_manual = CASE
                         WHEN destination_manual = 1 THEN 1
                         WHEN EXISTS (SELECT 1 FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)) AND p.destination_manual = 1) THEN 1
                         ELSE 0
                       END
                     WHERE id = ?1
                       AND EXISTS (SELECT 1 FROM pending_orders p WHERE lower(p.order_id) = lower(?2) AND (p.merchant IS NULL OR ?3 IS NULL OR lower(p.merchant) = lower(?3)))"""
              )
              .bind(box shipmentId, box order, nullable merchant)
          db
              .prepare(
                  """DELETE FROM pending_order_items
                     WHERE order_row_id IN (
                       SELECT id FROM pending_orders
                       WHERE lower(order_id) = lower(?1) AND (merchant IS NULL OR ?2 IS NULL OR lower(merchant) = lower(?2)))"""
              )
              .bind(box order, nullable merchant)
          db
              .prepare(
                  """DELETE FROM pending_orders
                     WHERE lower(order_id) = lower(?1) AND (merchant IS NULL OR ?2 IS NULL OR lower(merchant) = lower(?2))"""
              )
              .bind(box order, nullable merchant) ]
    | None -> []

let private addTrackedShipment (db: Database) (shipment: NewTrackedShipment) =
    async {
        match renameOrderEntry db shipment.Carrier shipment.TrackingNumber shipment.OrderId with
        | [] -> ()
        | statements ->
            let! _ = db.batch (List.toArray statements) |> await
            ()
        let now = if pollInterval shipment.Carrier None = None then None else Some(nowSeconds ())
        let! row =
            db
                .prepare(
                    """INSERT INTO shipments (id, carrier, tracking_number, label, next_poll_at, poll_requested_at, destination, order_id, merchant, order_url)
                       VALUES (?1, ?2, ?3, ?4, ?5, ?5, ?6, ?7, ?8, ?9)
                       ON CONFLICT (carrier, tracking_number) DO UPDATE SET
                         label = COALESCE(excluded.label, shipments.label),
                         destination = CASE WHEN shipments.destination_manual = 1 THEN shipments.destination
                                       ELSE COALESCE(excluded.destination, shipments.destination) END,
                         order_id = COALESCE(excluded.order_id, shipments.order_id),
                         merchant = COALESCE(excluded.merchant, shipments.merchant),
                         order_url = COALESCE(excluded.order_url, shipments.order_url),
                         poll_requested_at = COALESCE(shipments.poll_requested_at, excluded.poll_requested_at)
                       RETURNING id, merchant"""
                )
                .bind(
                    box (newId ()),
                    box (carrierName shipment.Carrier),
                    box shipment.TrackingNumber,
                    nullable shipment.Label,
                    nullable now,
                    nullable shipment.Destination,
                    nullable shipment.OrderId,
                    nullable shipment.Merchant,
                    nullable shipment.OrderUrl
                )
                .first ()
            |> await
        let id = required row "id"
        let storedMerchant = text row "merchant"
        match
            absorbOrderEntry db id shipment.TrackingNumber shipment.OrderId
            @ absorbPendingOrder db id shipment.OrderId storedMerchant
            @ insertOrder db id shipment.OrderId
            @ insertItems db id shipment.Items
            @ shareOrderDestination db shipment.OrderId
        with
        | [] -> ()
        | statements ->
            let! _ = db.batch (List.toArray statements) |> await
            ()
        let! stored = loadShipments db (Some id)
        return Reply.json 201 (stored |> List.head |> shipmentJson |> Json.serialize)
    }

let private addPendingOrder (db: Database) (pending: NewPendingOrder) =
    async {
        let! existingTracked =
            match pending.OrderId with
            | Some order ->
                db
                    .prepare(
                        """SELECT id FROM shipments
                           WHERE (lower(order_id) = lower(?1) OR EXISTS (SELECT 1 FROM shipment_orders o WHERE o.shipment_id = shipments.id AND lower(o.order_id) = lower(?1)))
                             AND (merchant IS NULL OR ?2 IS NULL OR lower(merchant) = lower(?2))
                           ORDER BY created_at DESC, id
                           LIMIT 1"""
                    )
                    .bind(box order, nullable pending.Merchant)
                    .first ()
                |> await
            | None -> async { return null }
        match text existingTracked "id" with
        | Some existingId ->
            let orderedAt = pending.OrderedAt |> Option.defaultWith nowIsoUtc
            let enrich =
                db
                    .prepare(
                        """UPDATE shipments SET
                             merchant = COALESCE(?2, merchant),
                             order_url = COALESCE(?3, order_url),
                             label = COALESCE(label, ?4),
                             estimated_delivery = COALESCE(estimated_delivery, ?5),
                             destination = CASE WHEN destination_manual = 1 THEN destination ELSE COALESCE(destination, ?6) END,
                             updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
                           WHERE id = ?1"""
                    )
                    .bind(
                        box existingId,
                        nullable pending.Merchant,
                        nullable pending.OrderUrl,
                        nullable pending.Label,
                        nullable pending.EstimatedDelivery,
                        nullable pending.Destination
                    )
            let orderEvent =
                db
                    .prepare(
                        """INSERT OR IGNORE INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                           SELECT ?1, ?2, 'Ordered', 'Order confirmed', NULL, 'order'
                           WHERE NOT EXISTS (SELECT 1 FROM tracking_events WHERE shipment_id = ?1 AND origin = 'order')"""
                    )
                    .bind(box existingId, box orderedAt)
            let statements =
                [ enrich; orderEvent ]
                @ insertOrder db existingId pending.OrderId
                @ insertItems db existingId pending.Items
                @ shareOrderDestination db pending.OrderId
            let! _ = db.batch (List.toArray statements) |> await
            let! stored = loadShipments db (Some existingId)
            return Reply.json 201 (stored |> List.head |> shipmentJson |> Json.serialize)
        | None ->
            let! existingPending =
                match pending.OrderId with
                | Some order ->
                    db
                        .prepare(
                            """SELECT id FROM pending_orders
                               WHERE lower(order_id) = lower(?1) AND (merchant IS NULL OR ?2 IS NULL OR lower(merchant) = lower(?2))
                               ORDER BY created_at DESC, id
                               LIMIT 1"""
                        )
                        .bind(box order, nullable pending.Merchant)
                        .first ()
                    |> await
                | None -> async { return null }
            match text existingPending "id" with
            | Some existingId ->
                let updateStmt =
                    db
                        .prepare(
                            """UPDATE pending_orders SET
                                 merchant = COALESCE(?2, merchant),
                                 label = COALESCE(?3, label),
                                 estimated_delivery = COALESCE(?4, estimated_delivery),
                                 order_url = COALESCE(?5, order_url),
                                 destination = CASE WHEN destination_manual = 1 THEN destination ELSE COALESCE(?6, destination) END,
                                 ordered_at = COALESCE(?7, ordered_at),
                                 updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
                               WHERE id = ?1"""
                        )
                        .bind(
                            box existingId,
                            nullable pending.Merchant,
                            nullable pending.Label,
                            nullable pending.EstimatedDelivery,
                            nullable pending.OrderUrl,
                            nullable pending.Destination,
                            nullable pending.OrderedAt
                        )
                let! _ = db.batch (List.toArray (updateStmt :: insertPendingItems db existingId pending.Items)) |> await
                let! stored = loadShipments db (Some existingId)
                return Reply.json 201 (stored |> List.head |> shipmentJson |> Json.serialize)
            | None ->
                let id = newId ()
                let orderedAt = pending.OrderedAt |> Option.defaultWith nowIsoUtc
                let insertStmt =
                    db
                        .prepare(
                            """INSERT INTO pending_orders (id, merchant, order_id, label, estimated_delivery, destination, order_url, ordered_at)
                               VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)"""
                        )
                        .bind(
                            box id,
                            nullable pending.Merchant,
                            nullable pending.OrderId,
                            nullable pending.Label,
                            nullable pending.EstimatedDelivery,
                            nullable pending.Destination,
                            nullable pending.OrderUrl,
                            box orderedAt
                        )
                let! _ = db.batch (List.toArray (insertStmt :: insertPendingItems db id pending.Items)) |> await
                let! stored = loadShipments db (Some id)
                return Reply.json 201 (stored |> List.head |> shipmentJson |> Json.serialize)
    }

let private addShipment (db: Database) (body: string) =
    async {
        match parseNewShipment body with
        | Error message -> return Routing.badRequest message
        | Ok(NewShipment.Tracked shipment) -> return! addTrackedShipment db shipment
        | Ok(NewShipment.Pending pending) -> return! addPendingOrder db pending
    }

[<Emit("new TextEncoder().encode($0).length")>]
let private utf8Length (text: string) : int = jsNative

let private addCapture (db: Database) (url: string) (body: string) =
    async {
        match Captures.parseNewCapture (queryParam url "kind") (queryParam url "url") body (utf8Length body) with
        | Error Captures.TooLarge -> return Reply.error 413 "TOO_LARGE" (sprintf "captures are limited to %d bytes" Captures.maxBytes)
        | Error(Captures.Invalid message) -> return Routing.badRequest message
        | Ok capture ->
            let id = newId ()
            let! _ =
                db.prepare("INSERT INTO amazon_captures (id, kind, url, html) VALUES (?1, ?2, ?3, ?4)")
                    .bind(box id, box capture.Kind, box capture.Url, box capture.Html)
                    .run ()
                |> await
            return Reply.json 201 (Json.JObject [ "id", Json.JString id ] |> Json.serialize)
    }

let private captureSummary (row: objnull) : Captures.CaptureSummary =
    { Id = required row "id"
      Kind = required row "kind"
      Url = required row "url"
      Bytes = int (required row "bytes")
      CreatedAt = required row "created_at" }

let private listCaptures (db: Database) =
    async {
        let! rows =
            db.prepare("SELECT id, kind, url, length(CAST(html AS BLOB)) AS bytes, created_at FROM amazon_captures ORDER BY created_at DESC, id")
                .all ()
            |> await
        let captures =
            rows.results
            |> List.ofArray
            |> List.map captureSummary
        return Reply.json 200 (Captures.listJson captures)
    }

let private notFound = Reply.error 404 "NOT_FOUND" "Not Found"

let private getCapture (db: Database) (id: string) =
    async {
        let! row = db.prepare("SELECT kind, url, html FROM amazon_captures WHERE id = ?1").bind(box id).first () |> await
        match text row "html" with
        | None -> return notFound
        | Some html ->
            return
                { Reply.Status = 200
                  Reply.Headers =
                    [ "content-type", "text/plain; charset=utf-8"
                      "x-capture-kind", required row "kind"
                      "x-capture-url", required row "url" ]
                  Reply.Body = Some html }
    }

let private deleteCapture (db: Database) (id: string) =
    async {
        let! row = db.prepare("DELETE FROM amazon_captures WHERE id = ?1 RETURNING id").bind(box id).first () |> await
        return if isNull row then notFound else { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
    }

type FetchResponse =
    abstract status: int
    abstract text: unit -> JS.Promise<string>

[<Emit("fetch($0, $1)")>]
let private httpFetch (url: string) (init: obj) : JS.Promise<FetchResponse> = jsNative

[<Emit("crypto.subtle.importKey('pkcs8', Uint8Array.from(atob($0.replace(/-----[^-]+-----|\\s/g, '')), c => c.charCodeAt(0)), { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])")>]
let private importSigningKey (pem: string) : JS.Promise<obj> = jsNative

[<Emit("crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, $0, new TextEncoder().encode($1)).then(b => new Uint8Array(b))")>]
let private sign (key: obj) (input: string) : JS.Promise<byte array> = jsNative

type private ApnsCredentials = { Key: string; KeyId: string; TeamId: string }

let private credentials (env: Env) =
    match env.apnsKey, env.apnsKeyId, env.apnsTeamId with
    | Some key, Some keyId, Some teamId when key <> "" && keyId <> "" && teamId <> "" -> Some { Key = key; KeyId = keyId; TeamId = teamId }
    | _ -> None

let mutable private cachedJwt: (string * int * string) option = None

let private apnsJwt (creds: ApnsCredentials) =
    async {
        let now = nowSeconds ()
        let cacheKey = creds.TeamId + "." + creds.KeyId
        match cachedJwt with
        | Some(key, issuedAt, jwt) when key = cacheKey && Push.jwtIsFresh issuedAt now -> return jwt
        | _ ->
            let input = Push.jwtSigningInput creds.KeyId creds.TeamId now
            let! key = importSigningKey creds.Key |> await
            let! signature = sign key input |> await
            let jwt = input + "." + Push.base64Url signature
            cachedJwt <- Some(cacheKey, now, jwt)
            return jwt
    }

let private origin (env: Env) (environment: Push.ApnsEnvironment option) =
    match env.apnsOrigin, environment with
    | Some origin, _ when origin <> "" -> origin
    | _, Some environment -> Push.host environment
    | _, None -> Push.host Push.Production

let private send (env: Env) (jwt: string) (environment: Push.ApnsEnvironment option) (token: string) (kind: Push.Kind) (body: string) =
    async {
        let headers =
            createObj (
                [ "authorization" ==> ("bearer " + jwt); "content-type" ==> "application/json" ]
                @ (Push.headers kind |> List.map (fun (name, value) -> name ==> value))
            )
        let! response = httpFetch (origin env environment + "/3/device/" + token) (createObj [ "method" ==> "POST"; "headers" ==> headers; "body" ==> body ]) |> await
        let! responseBody = response.text () |> await
        return Push.delivery response.status responseBody
    }

let private notify (env: Env) report (alert: Push.Alert) =
    async {
        match credentials env with
        | None -> ()
        | Some creds ->
            try
                let! jwt = apnsJwt creds
                let! devices = env.db.prepare("SELECT token, environment FROM devices").all () |> await
                let body = Push.payload alert
                for row in devices.results do
                    let token = required row "token"
                    let! delivered = send env jwt (text row "environment" |> Option.bind Push.parseEnvironment) token Push.Notification body
                    match delivered with
                    | Push.Sent -> ()
                    | Push.Unregistered ->
                        let! _ = env.db.prepare("DELETE FROM devices WHERE token = ?1").bind(box token).run () |> await
                        ()
                    | Push.Failed(status, _) -> report (ErrorTracking.Notification(Some status))
            with _ ->
                report (ErrorTracking.Notification None)
    }

let private registerDevice (db: Database) (token: string) (body: string) =
    async {
        match Push.DeviceToken.parse token, Push.parseRegistration body with
        | None, _ -> return Routing.badRequest "device token must be the hex APNs token"
        | _, Error message -> return Routing.badRequest message
        | Some token, Ok registration ->
            let device = Push.DeviceToken.value token
            let startToken =
                match registration.LiveActivityStartToken with
                | Push.Unchanged -> []
                | Push.Remove -> [ db.prepare("DELETE FROM live_activity_start_tokens WHERE device_token = ?1").bind(box device) ]
                | Push.Replace startToken ->
                    [ db
                          .prepare(
                              """INSERT INTO live_activity_start_tokens (device_token, push_token) VALUES (?1, ?2)
                                 ON CONFLICT (device_token) DO UPDATE SET push_token = excluded.push_token,
                                   updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')"""
                          )
                          .bind(box device, box (Push.DeviceToken.value startToken)) ]
            let upsert =
                db
                    .prepare(
                        """INSERT INTO devices (token, platform, environment) VALUES (?1, ?2, ?3)
                           ON CONFLICT (token) DO UPDATE SET platform = excluded.platform, environment = excluded.environment,
                             updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')"""
                    )
                    .bind(box device, box (Push.platformName registration.Platform), box (Push.environmentName registration.Environment))
            let! _ = db.batch (List.toArray (upsert :: startToken)) |> await
            return { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
    }

let private registerLiveActivity (db: Database) (key: string) (deviceToken: string) (body: string) =
    async {
        match Push.DeviceToken.parse deviceToken, Push.parseActivityToken body with
        | None, _ -> return Routing.badRequest "device token must be the hex APNs token"
        | _, Error message -> return Routing.badRequest message
        | Some device, Ok pushToken ->
            let! row =
                db
                    .prepare(
                        """INSERT INTO live_activities (activity_key, device_token, push_token)
                           SELECT ?1, ?2, ?3 WHERE EXISTS (SELECT 1 FROM live_activity_starts WHERE activity_key = ?1 AND ended_at IS NULL)
                           ON CONFLICT (activity_key, device_token) DO UPDATE SET push_token = excluded.push_token,
                             updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
                           RETURNING activity_key"""
                    )
                    .bind(box key, box (Push.DeviceToken.value device), box (Push.DeviceToken.value pushToken))
                    .first ()
                |> await
            return if isNull row then notFound else { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
    }

let private unregisterLiveActivity (db: Database) (key: string) (deviceToken: string) =
    async {
        match Push.DeviceToken.parse deviceToken with
        | None -> return Routing.badRequest "device token must be the hex APNs token"
        | Some device ->
            let! _ =
                db.prepare("DELETE FROM live_activities WHERE activity_key = ?1 AND device_token = ?2").bind(box key, box (Push.DeviceToken.value device)).run ()
                |> await
            return { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
    }

let private unregisterDevice (db: Database) (token: string) =
    async {
        match Push.DeviceToken.parse token with
        | None -> return Routing.badRequest "device token must be the hex APNs token"
        | Some token ->
            let! _ = db.prepare("DELETE FROM devices WHERE token = ?1").bind(box (Push.DeviceToken.value token)).run () |> await
            return { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
    }

let private livePackagesSql =
    """SELECT id, carrier, tracking_number, label, status, destination, destination_city, estimated_window_start, estimated_window_end
       FROM shipments s
       WHERE archived_at IS NULL AND EXISTS (
         SELECT 1 FROM tracking_events t WHERE t.shipment_id = s.id AND t.status = 'OutForDelivery' AND t.occurred_at >= ?1)"""

let private liveEventsSql =
    """SELECT t.shipment_id, t.occurred_at, t.status, t.description, t.location
       FROM tracking_events t JOIN shipments s ON s.id = t.shipment_id
       WHERE s.archived_at IS NULL AND EXISTS (
         SELECT 1 FROM tracking_events o WHERE o.shipment_id = s.id AND o.status = 'OutForDelivery' AND o.occurred_at >= ?1)"""

let private loadLivePackages (db: Database) (now: int) : Async<LiveActivity.Package list> =
    async {
        let since = Zones.dayOf Zones.eastern (now - 2 * 24 * 60 * 60)
        let! shipments = db.prepare(livePackagesSql).bind(box since).all () |> await
        let! events = db.prepare(liveEventsSql).bind(box since).all () |> await
        let byShipment =
            events.results
            |> List.ofArray
            |> List.groupBy (fun row -> required row "shipment_id")
            |> Map.ofList
        return
            shipments.results
            |> List.ofArray
            |> List.choose (fun row ->
                let id = required row "id"
                text row "status"
                |> Option.bind parseStatus
                |> Option.map (fun status ->
                    { LiveActivity.Package.Id = id
                      Title = Push.shipmentTitle (text row "label") (required row "carrier") (required row "tracking_number")
                      Carrier = required row "carrier"
                      Status = status
                      Place = text row "destination"
                      DestinationCity = text row "destination_city"
                      WindowStart = text row "estimated_window_start"
                      WindowEnd = text row "estimated_window_end"
                      Events =
                        byShipment.TryFind id
                        |> Option.defaultValue []
                        |> List.choose (fun e ->
                            parseStatus (required e "status")
                            |> Option.map (fun eventStatus ->
                                { Tracking.Event.OccurredAt = required e "occurred_at"
                                  Status = eventStatus
                                  Summary = required e "description"
                                  Location = text e "location" })) }))
    }

let private loadRunning (db: Database) : Async<(LiveActivity.Running * string) list> =
    async {
        let! rows = db.prepare("SELECT activity_key, day, place, started_at, content FROM live_activity_starts WHERE ended_at IS NULL").all () |> await
        return
            rows.results
            |> List.ofArray
            |> List.map (fun row ->
                let stored = required row "content"
                { LiveActivity.Running.Key = required row "activity_key"
                  Group = { Day = required row "day"; Place = text row "place" }
                  StartedAt = int (required row "started_at")
                  Rows = LiveActivity.parseStoredRows stored },
                stored)
    }

type private ActivityTarget =
    { Device: string
      PushToken: string
      Environment: Push.ApnsEnvironment option }

let private targets (db: Database) (sql: string) (binding: objnull array) =
    async {
        let! rows = db.prepare(sql).bind(binding).all () |> await
        return
            rows.results
            |> List.ofArray
            |> List.map (fun row ->
                { Device = required row "device_token"
                  PushToken = required row "push_token"
                  Environment = text row "environment" |> Option.bind Push.parseEnvironment })
    }

let private startTargetsSql =
    """SELECT t.device_token, t.push_token, d.environment FROM live_activity_start_tokens t JOIN devices d ON d.token = t.device_token"""

let private activityTargetsSql =
    """SELECT a.device_token, a.push_token, d.environment FROM live_activities a LEFT JOIN devices d ON d.token = a.device_token WHERE a.activity_key = ?1"""

let private pushActivity (env: Env) report (jwt: string) (targets: ActivityTarget list) (forget: ActivityTarget -> Statement) (event: Push.ActivityEvent) (rows: LiveActivity.Row list) (now: int) =
    async {
        let body = Push.activityPayload event (LiveActivity.contentState rows) now
        for target in targets do
            try
                let! delivered = send env jwt target.Environment target.PushToken (Push.activityKind event) body
                match delivered with
                | Push.Sent -> ()
                | Push.Unregistered ->
                    let! _ = (forget target).run () |> await
                    ()
                | Push.Failed(status, _) -> report (ErrorTracking.LiveActivity(Some status))
            with _ ->
                report (ErrorTracking.LiveActivity None)
    }

let private syncLiveActivities (env: Env) report =
    let db = env.db
    async {
        match credentials env with
        | None -> ()
        | Some creds ->
            let now = nowSeconds ()
            let! starters = targets db startTargetsSql [||]
            let! running = loadRunning db
            if not (List.isEmpty starters && List.isEmpty running) then
                let! packages = loadLivePackages db now
                let stored = running |> List.map (fun (activity, content) -> activity.Key, content) |> Map.ofList
                let decisions = LiveActivity.decide packages (List.map fst running) now
                if not (List.isEmpty decisions) then
                    let! jwt = apnsJwt creds
                    let forgetActivity key (target: ActivityTarget) =
                        db.prepare("DELETE FROM live_activities WHERE activity_key = ?1 AND device_token = ?2").bind(box key, box target.Device)
                    for decision in decisions do
                        match decision with
                        | LiveActivity.Start(group, rows, alert) when not (List.isEmpty starters) ->
                            let! claimed =
                                db
                                    .prepare(
                                        """INSERT OR IGNORE INTO live_activity_starts (activity_key, day, place, started_at, content)
                                           SELECT ?1 || '-' || (SELECT COUNT(*) + 1 FROM live_activity_starts WHERE day = ?1), ?1, ?2, ?3, ?4
                                           WHERE NOT EXISTS (SELECT 1 FROM live_activity_starts WHERE day = ?1 AND place IS ?2 AND ended_at IS NULL)
                                           RETURNING activity_key"""
                                    )
                                    .bind(box group.Day, nullable group.Place, box now, box (LiveActivity.storedRows rows))
                                    .first ()
                                |> await
                            match text claimed "activity_key" with
                            | None -> ()
                            | Some key ->
                                let forgetStarter (target: ActivityTarget) =
                                    db.prepare("DELETE FROM live_activity_start_tokens WHERE device_token = ?1").bind(box target.Device)
                                do! pushActivity env report jwt starters forgetStarter (Push.StartActivity(LiveActivity.attributes key group, alert)) rows now
                        | LiveActivity.Start _ -> ()
                        | LiveActivity.Update(key, rows, priority) ->
                            let! changed =
                                db
                                    .prepare("UPDATE live_activity_starts SET content = ?2 WHERE activity_key = ?1 AND ended_at IS NULL AND content = ?3 RETURNING activity_key")
                                    .bind(box key, box (LiveActivity.storedRows rows), box (stored.TryFind key |> Option.defaultValue ""))
                                    .first ()
                                |> await
                            if not (isNull changed) then
                                let! listening = targets db activityTargetsSql [| box key |]
                                do! pushActivity env report jwt listening (forgetActivity key) (Push.UpdateActivity priority) rows now
                        | LiveActivity.End(key, rows, dismissAt) ->
                            let! ended =
                                db
                                    .prepare("UPDATE live_activity_starts SET content = ?2, ended_at = ?3 WHERE activity_key = ?1 AND ended_at IS NULL RETURNING activity_key")
                                    .bind(box key, box (LiveActivity.storedRows rows), box now)
                                    .first ()
                                |> await
                            if not (isNull ended) then
                                let! listening = targets db activityTargetsSql [| box key |]
                                do! pushActivity env report jwt listening (forgetActivity key) (Push.EndActivity dismissAt) rows now
                                let! _ = db.prepare("DELETE FROM live_activities WHERE activity_key = ?1").bind(box key).run () |> await
                                ()
    }

let private syncLiveActivitiesQuietly (env: Env) report =
    async {
        try
            do! syncLiveActivities env report
        with _ ->
            report ErrorTracking.LiveActivitySync
    }

let private placeFromRow (row: objnull) : Places.Place option =
    Places.PlaceId.parse (required row "id")
    |> Option.map (fun id ->
        { Places.Id = id
          Places.Name = required row "name"
          Places.AddressLines = Places.parseStoredAddressLines (required row "address_lines") })

let private listPlaces (db: Database) =
    async {
        let! rows = db.prepare("SELECT id, name, address_lines FROM places ORDER BY position").all () |> await
        let places = rows.results |> List.ofArray |> List.choose placeFromRow
        return Reply.json 200 (Places.listJson places)
    }

let private replacePlaces (db: Database) (body: string) =
    async {
        match Places.parsePlaces body with
        | Error message -> return Routing.badRequest message
        | Ok places ->
            let inserts =
                places
                |> List.mapi (fun position place ->
                    db
                        .prepare("INSERT INTO places (id, position, name, address_lines) VALUES (?1, ?2, ?3, ?4)")
                        .bind(box (Places.PlaceId.value place.Id), box position, box place.Name, box (Places.addressLinesJson place.AddressLines)))
            let! _ = db.batch (List.toArray (db.prepare "DELETE FROM places" :: inserts)) |> await
            return Reply.json 200 (Places.listJson places)
    }

let private alertFor (row: objnull) (id: string) (next: Tracking.Status option) =
    Push.alertFor
        id
        (Push.shipmentTitle (text row "label") (required row "carrier") (required row "tracking_number"))
        (text row "status" |> Option.bind parseStatus)
        next

let private claimTimeout = 600
let private longPollCap = 20
let private longPollStep = 2000

let private claim (db: Database) =
    async {
        let! rows =
            db
                .prepare(
                    """UPDATE shipments SET poll_claimed_at = ?1
                       WHERE archived_at IS NULL AND poll_requested_at IS NOT NULL AND carrier IN """ + polledCarriersSql + """
                         AND (poll_claimed_at IS NULL OR poll_claimed_at <= ?1 - ?2)
                       RETURNING id, carrier, tracking_number"""
                )
                .bind(box (nowSeconds ()), box claimTimeout)
                .all ()
            |> await
        return
            rows.results
            |> List.ofArray
            |> List.map (fun row ->
                { RelayRequest.Id = required row "id"
                  Carrier = required row "carrier"
                  TrackingNumber = required row "tracking_number" })
    }

let private recordRelayPoll (db: Database) =
    async {
        let! _ =
            db
                .prepare(
                    """INSERT INTO relay_heartbeat (id, last_polled_at) VALUES (1, ?1)
                       ON CONFLICT (id) DO UPDATE SET last_polled_at = excluded.last_polled_at"""
                )
                .bind(box (nowSeconds ()))
                .run ()
            |> await
        ()
    }

let private relayRequests (db: Database) (url: string) =
    async {
        do! recordRelayPoll db
        let wait =
            queryParam url "wait"
            |> Option.bind (fun w ->
                match Int32.TryParse w with
                | true, n -> Some(max 0 (min longPollCap n))
                | _ -> None)
            |> Option.defaultValue 0
        let deadline = nowSeconds () + wait
        let mutable requests = []
        let! first = claim db
        requests <- first
        while List.isEmpty requests && nowSeconds () < deadline do
            do! Async.Sleep longPollStep
            let! next = claim db
            requests <- next
        return Reply.json 200 (relayRequestsJson requests)
    }

let private record (env: Env) report (result: RelayResult) =
    let db = env.db
    async {
        let! row = db.prepare("SELECT carrier, status, label, tracking_number, pickup_ready_at FROM shipments WHERE id = ?1").bind(box result.Id).first () |> await
        match (if isNull row then None else text row "carrier" |> Option.bind parseCarrier) with
        | None -> return false
        | Some carrier ->
            let now = nowSeconds ()
            let poll = ingest carrier result.Outcome
            let hasPickup = text row "pickup_ready_at" |> Option.isSome
            let status =
                if hasPickup then Some Tracking.ReadyForPickup
                else latestStatus poll |> Option.orElse (text row "status" |> Option.bind parseStatus)
            let nextCarrier =
                carrierToTryNext carrier (required row "tracking_number") (text row "status" |> Option.bind parseStatus) poll
            let nextPoll = pollInterval carrier status |> Option.map ((+) now)
            let error =
                match poll with
                | Unreadable reason -> Some reason
                | Tracked _ -> None
            let page =
                match poll with
                | Tracked page -> Some page
                | Unreadable _ -> None
            let events = page |> Option.map _.Events |> Option.defaultValue []
            let city = page |> Option.bind _.DestinationCity
            let estimate = estimateColumns (page |> Option.bind _.EstimatedDelivery)
            let inserts =
                events
                |> List.map (fun e ->
                    db
                        .prepare(
                            """INSERT INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                               VALUES (?1, ?2, ?3, ?4, ?5, 'carrier')
                               ON CONFLICT (shipment_id, occurred_at, description) DO UPDATE SET
                                 status = excluded.status, location = excluded.location, origin = 'carrier'"""
                        )
                        .bind(box result.Id, box e.OccurredAt, box (statusName e.Status), box e.Summary, nullable e.Location))
            let dropDeviceEvents =
                if List.isEmpty events then []
                else [ db.prepare("DELETE FROM tracking_events WHERE shipment_id = ?1 AND origin = 'device'").bind(box result.Id) ]
            let update =
                db
                    .prepare(
                        """UPDATE shipments SET status = COALESCE(?2, status), last_error = ?3, next_poll_at = ?4,
                             last_polled_at = ?5, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now'),
                             poll_requested_at = CASE WHEN ?9 = 'fedex' THEN ?5 ELSE NULL END, poll_claimed_at = NULL,
                             carrier = COALESCE(?9, carrier),
                             destination_city = COALESCE(?6, destination_city),
                             estimated_delivery = CASE WHEN ?7 = 1 THEN ?8 ELSE estimated_delivery END,
                             estimated_window_start = CASE
                               WHEN ?7 = 0 THEN estimated_window_start
                               WHEN ?11 IS NOT NULL THEN ?10
                               WHEN substr(COALESCE(estimated_window_start, estimated_window_end), 1, 10) = ?8 THEN estimated_window_start END,
                             estimated_window_end = CASE
                               WHEN ?7 = 0 THEN estimated_window_end
                               WHEN ?11 IS NOT NULL THEN ?11
                               WHEN substr(COALESCE(estimated_window_start, estimated_window_end), 1, 10) = ?8 THEN estimated_window_end END
                           WHERE id = ?1"""
                    )
                    .bind(
                        box result.Id,
                        nullable (status |> Option.map statusName),
                        nullable error,
                        nullable nextPoll,
                        box now,
                        nullable city,
                        box (if page.IsSome then 1 else 0),
                        nullable estimate.Date,
                        nullable (nextCarrier |> Option.map carrierName),
                        nullable estimate.WindowStart,
                        nullable estimate.WindowEnd
                    )
            let! _ = db.batch (List.toArray (dropDeviceEvents @ inserts @ [ update ])) |> await
            match alertFor row result.Id status with
            | Some alert -> do! notify env report alert
            | None -> ()
            return true
    }

let private putShipmentEvents (env: Env) report (id: string) (body: string) =
    let db = env.db
    async {
        match parseDeviceUpdate body with
        | Error message -> return Routing.badRequest message
        | Ok update ->
            let! row = db.prepare("SELECT id, carrier, status, label, tracking_number, merchant FROM shipments WHERE id = ?1").bind(box id).first () |> await
            if isNull row then
                return notFound
            else
                let absorb =
                    absorbOrderEntry db id (required row "tracking_number") update.OrderId
                    @ absorbPendingOrder db id update.OrderId (text row "merchant")
                let inserts =
                    update.Events
                    |> List.map (fun e ->
                        if update.Pickup.IsSome then
                            db
                                .prepare(
                                    """INSERT INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                                       VALUES (?1, ?2, ?3, ?4, ?5, 'pickup')
                                       ON CONFLICT (shipment_id, occurred_at, description) DO UPDATE SET
                                         status = excluded.status, location = excluded.location, origin = 'pickup'"""
                                )
                                .bind(box id, box e.OccurredAt, box (statusName e.Status), box e.Summary, nullable e.Location)
                        else
                            db
                                .prepare(
                                    """INSERT INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                                       SELECT ?1, ?2, ?3, ?4, ?5, 'device'
                                       WHERE NOT EXISTS (
                                         SELECT 1 FROM shipments s JOIN tracking_events t ON t.shipment_id = s.id
                                         WHERE s.id = ?1 AND s.carrier IN """ + polledCarriersSql + """ AND t.origin = 'carrier')
                                       ON CONFLICT (shipment_id, occurred_at, description) DO UPDATE SET
                                         status = excluded.status, location = excluded.location"""
                                )
                                .bind(box id, box e.OccurredAt, box (statusName e.Status), box e.Summary, nullable e.Location))
                let updateStmt =
                    db
                        .prepare(
                            """UPDATE shipments SET status = COALESCE(?2, status), estimated_delivery = COALESCE(?3, estimated_delivery),
                                 label = COALESCE(?12, label),
                                 estimated_window_start = CASE WHEN ?3 IS NOT NULL THEN ?10 ELSE estimated_window_start END,
                                 estimated_window_end = CASE WHEN ?3 IS NOT NULL THEN ?11 ELSE estimated_window_end END,
                                 source = CASE WHEN carrier IN """ + polledCarriersSql + """ THEN source ELSE 'device' END, last_error = NULL,
                                 destination = CASE WHEN destination_manual = 1 THEN destination ELSE COALESCE(?4, destination) END,
                                 order_id = COALESCE(?5, order_id),
                                 pickup_room = COALESCE(?6, pickup_room),
                                 pickup_location = COALESCE(?7, pickup_location),
                                 pickup_pin = COALESCE(?8, pickup_pin),
                                 pickup_ready_at = COALESCE(?9, pickup_ready_at),
                                 next_poll_at = CASE WHEN ?9 IS NOT NULL THEN NULL ELSE next_poll_at END,
                                 updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
                               WHERE id = ?1"""
                        )
                        .bind(
                            box id,
                            nullable (update.Status |> Option.map statusName),
                            nullable update.EstimatedDelivery,
                            nullable update.Destination,
                            nullable update.OrderId,
                            nullable (update.Pickup |> Option.map _.Room),
                            nullable (update.Pickup |> Option.bind _.Location),
                            nullable (update.Pickup |> Option.bind _.Pin),
                            nullable (update.Pickup |> Option.map _.ReadyAt),
                            nullable (update.EstimatedWindow |> Option.map _.Start),
                            nullable (update.EstimatedWindow |> Option.map _.End),
                            nullable update.Label
                        )
                let photo =
                    update.DeliveryPhoto
                    |> Option.toList
                    |> List.map (fun p ->
                        db
                            .prepare(
                                """INSERT INTO delivery_photos (shipment_id, content_type, data) VALUES (?1, ?2, ?3)
                                   ON CONFLICT (shipment_id) DO UPDATE SET content_type = excluded.content_type, data = excluded.data,
                                     created_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')"""
                            )
                            .bind(box id, box p.ContentType, box p.Data))
                let! _ = db.batch (List.toArray (absorb @ inserts @ insertOrder db id update.OrderId @ insertItems db id update.Items @ photo @ [ updateStmt ] @ shareOrderDestination db update.OrderId)) |> await
                let! stored = loadShipments db (Some id)
                let shipment = List.head stored
                let alert =
                    alertFor row id (parseStatus shipment.Status)
                    |> Option.map (fun a ->
                        match shipment.Pickup with
                        | Some p when parseStatus shipment.Status = Some Tracking.ReadyForPickup ->
                            { a with Body = sprintf "Ready for pickup: %s" (pickupSummary p) }
                        | _ -> a)
                match alert with
                | Some alert -> do! notify env report alert
                | None -> ()
                do! syncLiveActivitiesQuietly env report
                return Reply.json 200 (shipmentJson shipment |> Json.serialize)
    }

let private getDeliveryPhoto (db: Database) (id: string) =
    async {
        let! row = db.prepare("SELECT content_type, data FROM delivery_photos WHERE shipment_id = ?1").bind(box id).first () |> await
        match text row "content_type", text row "data" with
        | Some contentType, Some data -> return Reply.json 200 (deliveryPhotoJson { ContentType = contentType; Data = data } |> Json.serialize)
        | _ -> return notFound
    }

let private deleteShipment (db: Database) (id: string) =
    async {
        let! results =
            db.batch
                [| db.prepare("DELETE FROM tracking_events WHERE shipment_id = ?1").bind(box id)
                   db.prepare("DELETE FROM shipments WHERE id = ?1 RETURNING id").bind(box id)
                   db.prepare("DELETE FROM pending_order_items WHERE order_row_id = ?1").bind(box id)
                   db.prepare("DELETE FROM pending_orders WHERE id = ?1 RETURNING id").bind(box id) |]
            |> await
        let rows = results :?> Rows array
        let deletedTracked = not (Array.isEmpty rows.[1].results)
        let deletedPending = not (Array.isEmpty rows.[3].results)
        return if deletedTracked || deletedPending then { Reply.Status = 204; Reply.Headers = []; Reply.Body = None } else notFound
    }

let private attachTracking (db: Database) (id: string) (carrier: Carrier) (trackingNumber: string) =
    async {
        let! pendingRow =
            db
                .prepare(
                    """SELECT id, merchant, order_id, label, estimated_delivery, destination, destination_manual, order_url, ordered_at, archived_at
                       FROM pending_orders WHERE id = ?1"""
                )
                .bind(box id)
                .first ()
            |> await
        if isNull pendingRow then
            let! trackedRow = db.prepare("SELECT id FROM shipments WHERE id = ?1").bind(box id).first () |> await
            if isNull trackedRow then
                return notFound
            else
                return Routing.badRequest "shipment already has a tracking number"
        else
            let carrierText = carrierName carrier
            let! existingRow =
                db.prepare("SELECT id FROM shipments WHERE carrier = ?1 AND tracking_number = ?2").bind(box carrierText, box trackingNumber).first () |> await
            match text existingRow "id" with
            | Some existingId ->
                let pendingManual = if text pendingRow "destination_manual" = Some "1" then 1 else 0
                let statements =
                    [ db
                          .prepare(
                              """INSERT INTO shipment_items (shipment_id, title, image_url)
                                 SELECT ?1, title, image_url FROM pending_order_items WHERE order_row_id = ?2
                                 ON CONFLICT (shipment_id, title) DO UPDATE SET image_url = COALESCE(shipment_items.image_url, excluded.image_url)"""
                          )
                          .bind(box existingId, box id)
                      db
                          .prepare(
                              """INSERT OR IGNORE INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                                 SELECT ?1, ?2, 'Ordered', 'Order confirmed', NULL, 'order'
                                 WHERE NOT EXISTS (SELECT 1 FROM tracking_events WHERE shipment_id = ?1 AND origin = 'order')"""
                          )
                          .bind(box existingId, box (required pendingRow "ordered_at"))
                      db
                          .prepare(
                              """UPDATE shipments SET
                                   merchant = COALESCE(merchant, ?2),
                                   order_url = COALESCE(order_url, ?3),
                                   label = COALESCE(label, ?4),
                                   order_id = COALESCE(order_id, ?5),
                                   estimated_delivery = COALESCE(estimated_delivery, ?6),
                                   destination = CASE
                                     WHEN destination_manual = 1 THEN destination
                                     WHEN ?8 = 1 THEN ?7
                                     ELSE COALESCE(destination, ?7)
                                   END,
                                   destination_manual = CASE WHEN destination_manual = 1 OR ?8 = 1 THEN 1 ELSE 0 END,
                                   updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
                                 WHERE id = ?1"""
                          )
                          .bind(
                              box existingId,
                              nullable (text pendingRow "merchant"),
                              nullable (text pendingRow "order_url"),
                              nullable (text pendingRow "label"),
                              nullable (text pendingRow "order_id"),
                              nullable (text pendingRow "estimated_delivery"),
                              nullable (text pendingRow "destination"),
                              box pendingManual
                          ) ]
                    @ insertOrder db existingId (text pendingRow "order_id")
                    @ [ db.prepare("DELETE FROM pending_order_items WHERE order_row_id = ?1").bind(box id)
                        db.prepare("DELETE FROM pending_orders WHERE id = ?1").bind(box id) ]
                let! _ = db.batch (List.toArray statements) |> await
                let! stored = loadShipments db (Some existingId)
                return Reply.json 200 (stored |> List.head |> shipmentJson |> Json.serialize)
            | None ->
                let pollNow = if pollInterval carrier None = None then None else Some(nowSeconds ())
                let statements =
                    [| db
                           .prepare(
                               """INSERT INTO shipments (
                                    id, carrier, tracking_number, label, status, estimated_delivery,
                                    next_poll_at, poll_requested_at, destination, destination_manual,
                                    order_id, merchant, order_url, created_at, archived_at)
                                  SELECT id, ?2, ?3, label, 'unknown', estimated_delivery,
                                    ?4, ?4, destination, destination_manual,
                                    order_id, merchant, order_url, created_at, archived_at
                                  FROM pending_orders WHERE id = ?1"""
                           )
                           .bind(box id, box carrierText, box trackingNumber, nullable pollNow)
                       db
                           .prepare(
                               """INSERT INTO shipment_items (shipment_id, title, image_url)
                                  SELECT order_row_id, title, image_url FROM pending_order_items WHERE order_row_id = ?1"""
                           )
                           .bind(box id)
                       db
                           .prepare(
                               """INSERT OR IGNORE INTO shipment_orders (shipment_id, order_id)
                                  SELECT id, order_id FROM pending_orders WHERE id = ?1 AND order_id IS NOT NULL"""
                           )
                           .bind(box id)
                       db
                           .prepare(
                               """INSERT OR IGNORE INTO tracking_events (shipment_id, occurred_at, status, description, location, origin)
                                  SELECT id, ordered_at, 'Ordered', 'Order confirmed', NULL, 'order'
                                  FROM pending_orders WHERE id = ?1"""
                           )
                           .bind(box id)
                       db.prepare("DELETE FROM pending_order_items WHERE order_row_id = ?1").bind(box id)
                       db.prepare("DELETE FROM pending_orders WHERE id = ?1").bind(box id) |]
                let! _ = db.batch statements |> await
                let! stored = loadShipments db (Some id)
                return Reply.json 200 (stored |> List.head |> shipmentJson |> Json.serialize)
    }

let private patchShipment (db: Database) (id: string) (body: string) =
    async {
        let applyUpdate (trackedStmt: Statement) (pendingStmt: Statement) =
            async {
                let! row = trackedStmt.first () |> await
                let! updated = if isNull row then pendingStmt.first () |> await else async { return row }
                if isNull updated then
                    return notFound
                else
                    let! stored = loadShipments db (Some id)
                    return Reply.json 200 (stored |> List.head |> shipmentJson |> Json.serialize)
            }
        match parseShipmentChange body with
        | Error message -> return Routing.badRequest message
        | Ok(AttachTracking(carrier, trackingNumber)) -> return! attachTracking db id carrier trackingNumber
        | Ok(ChooseDestination destination) ->
            return!
                applyUpdate
                    (db.prepare("UPDATE shipments SET destination = ?2, destination_manual = 1 WHERE id = ?1 RETURNING id").bind(box id, nullable destination))
                    (db
                        .prepare(
                            "UPDATE pending_orders SET destination = ?2, destination_manual = 1, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?1 RETURNING id"
                        )
                        .bind(box id, nullable destination))
        | Ok(SetArchived true) ->
            return!
                applyUpdate
                    (db
                        .prepare(
                            "UPDATE shipments SET archived_at = COALESCE(archived_at, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE id = ?1 RETURNING id"
                        )
                        .bind(box id))
                    (db
                        .prepare(
                            "UPDATE pending_orders SET archived_at = COALESCE(archived_at, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')), updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?1 RETURNING id"
                        )
                        .bind(box id))
        | Ok(SetArchived false) ->
            return!
                applyUpdate
                    (db.prepare("UPDATE shipments SET archived_at = NULL WHERE id = ?1 RETURNING id").bind(box id))
                    (db
                        .prepare("UPDATE pending_orders SET archived_at = NULL, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?1 RETURNING id")
                        .bind(box id))
    }

let private relayResults (env: Env) report (body: string) =
    async {
        match parseRelayResults body with
        | Error message -> return Routing.badRequest message
        | Ok results ->
            let mutable recorded = 0
            for result in results do
                let! known = record env report result
                if known then recorded <- recorded + 1
            do! syncLiveActivitiesQuietly env report
            return Reply.json 200 (Json.JObject [ "recorded", Json.JNumber(float recorded) ] |> Json.serialize)
    }

let private handle (request: Request) (env: Env) report (route: Routing.Route) =
    async {
        match route with
        | Routing.ListShipments -> return! listShipments env.db
        | Routing.AddShipment ->
            let! body = request.text () |> await
            return! addShipment env.db body
        | Routing.RelayRequests -> return! relayRequests env.db request.url
        | Routing.RelayFailure ->
            let accept incident =
                report incident
                { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
            match request.headers.get "x-shipline-relay-failure" with
            | Some "poll" -> return accept ErrorTracking.RelayPoll
            | Some "results" -> return accept ErrorTracking.RelayResults
            | _ -> return Routing.badRequest "expected poll or results"
        | Routing.RelayResults ->
            let! body = request.text () |> await
            return! relayResults env report body
        | Routing.ListCaptures -> return! listCaptures env.db
        | Routing.AddCapture ->
            let! body = request.text () |> await
            return! addCapture env.db request.url body
        | Routing.GetCapture id -> return! getCapture env.db id
        | Routing.DeleteCapture id -> return! deleteCapture env.db id
        | Routing.PutShipmentEvents id ->
            let! body = request.text () |> await
            return! putShipmentEvents env report id body
        | Routing.GetDeliveryPhoto id -> return! getDeliveryPhoto env.db id
        | Routing.DeleteShipment id -> return! deleteShipment env.db id
        | Routing.RegisterDevice token ->
            let! body = request.text () |> await
            return! registerDevice env.db token body
        | Routing.UnregisterDevice token -> return! unregisterDevice env.db token
        | Routing.RegisterLiveActivity(key, token) ->
            let! body = request.text () |> await
            return! registerLiveActivity env.db key token body
        | Routing.UnregisterLiveActivity(key, token) -> return! unregisterLiveActivity env.db key token
        | Routing.ListPlaces -> return! listPlaces env.db
        | Routing.ReplacePlaces ->
            let! body = request.text () |> await
            return! replacePlaces env.db body
        | Routing.PatchShipment id ->
            let! body = request.text () |> await
            return! patchShipment env.db id body
        | other ->
            let version = env.versionMetadata |> Option.map (fun metadata -> metadata.id)
            return Routing.reply version other
    }

[<Emit("({ ...$0, DB: $1 })")>]
let private withDatabase (env: Env) (database: Database) : Env = jsNative

let private patient (bindings: Env) =
    withDatabase bindings (waitingOutExports bindings.db)

let private alerting (env: Env) =
    Alerting.settings
        env.errorTrackingHost
        env.errorTrackingKey
        env.alertsUrl
        env.alertsHeartbeatToken
        (env.versionMetadata |> Option.map (fun metadata -> metadata.id))

[<Emit("""(async () => {
    const reader = $0.body?.getReader();
    if (!reader) return '';
    const bytes = new Uint8Array($1);
    let size = 0;
    while (true) {
        const { done, value } = await reader.read();
        if (done) return new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, size));
        if (size + value.length > bytes.length) {
            await reader.cancel();
            return undefined;
        }
        bytes.set(value, size);
        size += value.length;
    }
})()""")>]
let private boundedText (request: Request) (limit: int) : JS.Promise<string option> = jsNative

let private nativeError (request: Request) env context =
    async {
        let invalid = Routing.badRequest "Invalid native error report"
        try
            let! body = boundedText request 256 |> await
            match body with
            | None -> return Reply.error 413 "TOO_LARGE" "Native error report too large"
            | Some body ->
                JS.JSON.parse body |> ignore
                match ErrorTracking.parseNative body with
                | None -> return invalid
                | Some report ->
                    if Alerting.reportNative (alerting env) context (nowSeconds ()) report then
                        return { Reply.Status = 204; Reply.Headers = []; Reply.Body = None }
                    else
                        return Reply.error 429 "RATE_LIMITED" "Repeated native error report"
        with _ ->
            return invalid
    }

let fetch (request: Request) (bindings: Env) (context: Alerting.Context) : JS.Promise<Response> =
    let env = patient bindings
    let route = Routing.route request.method (pathname request.url)
    async {
        let token = env.apiToken |> Option.defaultValue ""
        let! reply =
            if Routing.needsToken route && not (authorized token (request.headers.get "authorization")) then
                async { return Routing.unauthorized }
            elif route = Routing.NativeError then
                nativeError request env context
            else
                async {
                    try
                        let report = Alerting.handledReporter (lazy (alerting env)) context
                        return! handle request env report route
                    with ex ->
                        JS.console.error ("request failed", ex)
                        Alerting.report (alerting env) context (ErrorTracking.Fetch(request.method, request.url)) ex
                        return Reply.error 500 "INTERNAL" "Internal Server Error"
                }
        return toResponse (request.method <> "HEAD") reply
    }
    |> Async.StartAsPromise

let private relayLastPolledAt (db: Database) =
    async {
        let! row = db.prepare("SELECT last_polled_at FROM relay_heartbeat WHERE id = 1").first () |> await

        return
            text row "last_polled_at"
            |> Option.bind (fun polledAt ->
                match Int32.TryParse polledAt with
                | true, seconds -> Some seconds
                | _ -> None)
    }

let private afterTick (env: Env) (context: Alerting.Context) (expression: string) (now: int) (tick: JS.Promise<unit>) =
    async {
        let settings = alerting env
        let! ticked = tick |> Async.AwaitPromise |> Async.Catch

        match ticked with
        | Choice2Of2 failure ->
            Alerting.report settings context (ErrorTracking.Cron expression) failure
            return raise failure
        | Choice1Of2() ->
            let! polledAt = relayLastPolledAt env.db |> Async.Catch

            do!
                Alerting.sendHeartbeats
                    settings
                    now
                    (match polledAt with
                     | Choice1Of2 seen -> seen
                     | Choice2Of2 _ -> None)
    }
    |> Async.StartAsPromise

let private syncAndReport (env: Env) (context: Alerting.Context) (tick: JS.Promise<unit>) =
    async {
        let! ticked = tick |> Async.AwaitPromise |> Async.Catch
        match ticked with
        | Choice2Of2 _ -> ()
        | Choice1Of2() ->
            let report = Alerting.handledReporter (lazy (alerting env)) context
            do! syncLiveActivitiesQuietly env report
    }
    |> Async.StartAsPromise

let scheduled (controller: obj) (bindings: Env) (context: Alerting.Context) : unit =
    let env = patient bindings
    let now = nowSeconds ()
    let work =
        env.db
            .prepare(
                """UPDATE shipments SET poll_requested_at = ?1
                   WHERE archived_at IS NULL AND poll_requested_at IS NULL AND carrier IN """ + polledCarriersSql + """
                     AND next_poll_at IS NOT NULL AND next_poll_at <= ?1"""
            )
            .bind(box now)
            .run ()
        |> Async.AwaitPromise
        |> Async.Ignore
        |> Async.StartAsPromise
    let expression: string option = controller?cron
    let cron = Option.defaultValue "*/5 * * * *" expression
    context.waitUntil (afterTick env context cron now work)
    context.waitUntil (syncAndReport env context work)

exportDefault (createObj [ "fetch" ==> fetch; "scheduled" ==> scheduled ])
