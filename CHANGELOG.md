# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [Unreleased]

### Added

### Changed

### Deprecated

### Removed

### Fixed

### Security

[Unreleased]: https://github.com/hanami/hanami-router/compare/v3.1.0...main

## [3.1.0] - 2026-12-21

### Added

- Add `Hanami::Router#use`, to add Rack middleware to the router. In a Hanami app, `use` in your routes now calls this. (@timriley in #316)

  ```ruby
  Hanami::Router.new do
    use Rack::MethodOverride

    scope "admin" do
      use AdminAuthentication
      get "/", to: "admin.dashboard"
    end
  end
  ```

  Middleware outside any `scope` runs for every request, before routing, and can change the request (as `Rack::MethodOverride` does) in a way that influences the routing. Middleware inside a `scope` runs only for the routes defined in that scope, after the router chooses the route. It can't send the request to a different route: if it changes the request method, the router responds with 405.

  For a request that matches no route, the middleware of the deepest scope matching the path still runs, before the 404 or 405. So authentication in `scope "admin"` also covers unknown paths under `/admin`. Scope blocks with the same path share their middleware.
- Allow `scope` without a path, to give routes their own middleware without changing their paths or names. (@timriley in #316)

  ```ruby
  scope do
    use RateLimit
    post "/sign_in", to: "sessions.create"
  end
  ```
- Populate `env["router.path_params"]`, holding only the params from the request path, with symbol keys. Unlike `env["router.params"]`, it never holds params from the query string or body. This allows you to distinguish a path param (which should take precedence) from a query or body param of the same name. Also add `RecognizedRoute#path_params`. (@timriley in #318)
- Add `Hanami::Router::Params`, to give any endpoint the same params as block endpoints: `#path`, `#query`, `#body`, and all of them merged with `#to_h` and `#[]`. The query string and body are parsed only when first asked for. If they cannot be parsed, it raises `Hanami::Router::ParamsParsingError`. (@timriley in #318)

  ```ruby
  patch "/books/:id", to: ->(env) {
    params = Hanami::Router::Params.new(env)
    params.path  # => {id: "1"}
    params.query # => {page: "2"}
    params.body  # => {title: "Dune"}
    params[:id]  # => "1"
    # ...
  }
  ```
- Add `path_params`, `query_params` and `body_params` to block endpoints, to read each source of params on its own. The query string and body are parsed only when first asked for. Also add `request_params`, which returns the request's `Hanami::Router::Params` (see below). (@timriley in #318)

  ```ruby
  patch "/books/:id" do
    path_params    # => {id: "1"}
    query_params   # => {page: "2"}
    body_params    # => {title: "Dune"}
    request_params # => #<Hanami::Router::Params>
  end
  ```
- Add `Hanami::Router#routes`, returning a frozen array of the router's routes, in the order they were defined. The router now records its routes at all times, so they are available at runtime (for example, to list them on a "not found" error page). (@afomera and @timriley in #306)
- Make `Hanami::Router::Formatter::HumanFriendly` and `Hanami::Router::Formatter::CSV` public API. A formatter is any object that responds to `#call(routes, **options)` and returns a String. Use one to render routes: `Hanami::Router::Formatter::HumanFriendly.new.call(router.routes)`. (@timriley in #306)
- Add `query`, to define routes for the HTTP QUERY method: `query "/search", to: "search.index"`. The router defines this method only when Rack defines `Rack::QUERY`. No released version of Rack defines it yet, so for now `query` is available only with an unreleased Rack. (@katafrakt in #307)

### Changed

- **Breaking:** Middleware from `use` inside a `scope` now belongs to the routes defined in that scope's blocks, not to every request path that starts with the scope's path. The router chooses the route first, and then runs the middleware of the scopes the route was defined in. (@timriley in #316; @timriley, @thegraystack in GHSA-3rqp-v47r-m76g)

  This changes which middleware runs for some requests in Hanami apps upgrading from 3.0:

  - A route defined outside a scope's blocks no longer runs that scope's middleware, even when its path starts with the scope's path.

    ```ruby
    scope "admin" do
      use AdminAuthentication
      get "/dashboard", to: "admin.dashboard" # runs AdminAuthentication
    end

    get "/admin/login", to: "sessions.new"   # outside the scope: doesn't run AdminAuthentication
    ```
  - A mount or globbed route runs only the middleware of its own scopes. It doesn't run the middleware of a deeper scope, even when the request path goes on into that scope's path.
  - When scope middleware changes the request's path, the router does not route the request again: the request still goes to the route the router already chose. If scope middleware changes the request method, the router responds with 405. Put middleware that should affect routing outside any `scope`, or in front of the app, such as in `config.ru`.

  Because the middleware comes from the route itself, it can no longer differ from the route the router chooses. This is a new design for the problems fixed in 3.0.2 for GHSA-3rqp-v47r-m76g (percent-encoded paths, mount prefixes and competing scopes).

  Check that your authentication and other scope middleware still covers the routes it needs to. To keep the old coverage, define those routes inside the scope, or `use` the middleware in each scope that needs it.
- In `env["router.params"]`, give body params priority over query string params of the same name. This is consistent with block endpoints, `Hanami::Router::Params`, and params in Hanami actions. This covers form bodies and bodies parsed by a body parser, such as JSON. Path params still have priority over both, and params that earlier middleware put in `env["router.params"]` have the lowest priority. (@timriley in #322)

  For example, a `PATCH /books/1?title=Old` request with the form body `title=New` now gives `{title: "New", id: "1"}`, not `{title: "Old", id: "1"}`.
- In block endpoints, `params` now gives body params priority over query string params of the same name. Path params still have priority over both. (@timriley in #318)

  This is the same order as in Hanami actions and Rack (`Rack::Request#params`). The old order (query string over body) came only from the order the router merged them in. The body is also the more deliberate input: it holds what the client chose to submit, while anyone can add params to a URL's query string, such as in a link or a form's `action`.
- `Hanami::Middleware::BodyParser` no longer sets `env["router.params"]`. It only parses the body into `env["router.parsed_body"]`, and the router merges it into `env["router.params"]` with the other params, in their order. (@timriley in #322)

  Before, the body parser replaced any `router.params` already there with the parsed body. So params from earlier middleware were lost, and a router mounted at a path with params (such as `/stations/:station_id`) that used a body parser lost the mount's path params.

  Use the body parser in front of the router, or as router middleware with `use`, as before. If you use it with no router after it (such as in front of a mounted Rack app), `router.params` no longer has the body params: read them with `Hanami::Router::Params.new(env).body`, or from `env["router.parsed_body"]`.
- In block endpoints, `params` now includes the fields and files from a multipart form body, so file uploads work out of the box, without a body parser. (@timriley in #318)
- In block endpoints, return 400 Bad Request when the query string or request body can't be parsed for `params`. (@timriley in #318)
- Raise `FrozenError` when adding a route to, or mounting an app on, a frozen router. Previously, the route was added to the routing tables and served requests, even though the router was frozen. (@timriley in #306)
- Raise `FrozenError` when adding middleware with `use` to a frozen router, or to a scope after the router has built that scope's middleware. The router builds each middleware once, when it is frozen or serves its first request. Add all middleware while defining your routes. (@timriley in #316)
- Generate most paths without Mustermann, making `#path` and `#url` around 10 times faster, and routers with many named routes quicker to build. (@parndt in #311)
- Skip parsing params for requests with no query string or form body. This makes routing these requests up to a third faster. (@timriley in #316)
- Make requests that match no route (404 and 405 responses) about 1.3 times faster, and make turning query strings and form fields into params cheaper. (@parndt in #317)
- Make requests with a JSON body about 10% faster. (@timriley in #322)
- Keep fewer objects in memory for each route, and allocate fewer objects for each request. (@timriley in #323)

### Removed

- **Breaking:** Remove `Hanami::Middleware::App`, the separate layer in front of the router that ran the middleware from `use` in Hanami routes. The router now runs this middleware itself (see `Hanami::Router#use` above). Hanami 3.0 needs `Hanami::Middleware::App`, so it does not work with hanami-router 3.1. Upgrade hanami to v3.1 at the same time as hanami-router. (@timriley in #316)
- **Breaking:** Remove `Hanami::Router::Inspector`, the `inspector:` argument to `Hanami::Router.new`, and `Hanami::Router#inspector`. Use `#routes` with a formatter instead: `Hanami::Router::Formatter::HumanFriendly.new.call(router.routes)`. If you use hanami and hanami-cli, upgrade those to v3.1, which use the formatters directly. (@timriley in #306)

### Fixed

- When the router can't parse a request's query string or form body (such as `?a=1&a[b]=2`, `?q=%zz`, or a key that is not valid UTF-8 like `?%ff=1`), leave it out of `env["router.params"]` instead of raising an error. Before, the router raised the error before calling the endpoint, which gave a 500. Now the endpoint is called and can handle the error itself. (@timriley in #319)

  Block endpoints respond with 400 Bad Request when they read `params`, `query_params` or `body_params`. Other endpoints can use `Hanami::Router::Params`, which raises `Hanami::Router::ParamsParsingError` for params it can't parse.

  When using the router in a full Hanami app, Hanami actions already respond with 400 Bad Request, or run your `config.handle_exception` handler for `Hanami::Action::ParamsParsingError`.
- In a mounted router, don't let a query string or body param replace a path param from the mount in `env["router.params"]`. For example, with a router mounted at `/stations/:station_id`, `/stations/5/books/1?station_id=9` now gives `station_id: "5"`, not `station_id: "9"`. This is the same as in `Hanami::Router::Params` and Hanami actions. (@timriley in #322)
- Don't let an optional path segment that doesn't match erase a query string or form param of the same name in `env["router.params"]` and block endpoint `params`. For example, with the route `/books/:id(.:format)`, `/books/1?format=pdf` now gives `format: "pdf"`, not `format: nil`. (@timriley in #320)
- Include a form body in `env["router.params"]` when its content type has a space or comma after the media type, such as `application/x-www-form-urlencoded ; charset=utf-8`. The router now reads the media type the same way as Rack, `Hanami::Router::Params` and Hanami actions. (@timriley in #322)
- Allow route names to give only a prefix, with an `as:` of `[prefix, nil]`. Previously, this gave a name with a trailing underscore. For example, `scope "admin" do get "/", to: dashboard, as: [:dashboard, nil] end` now gives `dashboard_admin`, rather than `dashboard_admin_`. (@timriley in #314)
- Apply Rack env options given as the second argument to `Router#recognize` for a path, such as `recognize("/images", method: :post)`. Before, the router ignored these options, and recognized the route as a GET. (@cllns in #301)

[3.1.0]: https://github.com/hanami/hanami-router/compare/v3.0.0...v3.1.0

## [3.1.0.rc1] - 2026-11-27

Pre-release. All changes are included in the 3.1.0 notes above. See the [3.1.0.rc1 CHANGELOG](https://github.com/hanami/hanami-router/blob/v3.1.0.rc1/CHANGELOG.md) for the notes as released.

[3.1.0.rc1]: https://github.com/hanami/hanami-router/compare/v3.0.0...v3.1.0.rc1

## [3.0.2] - 2026-12-09

### Fixed

- Fix a memory leak where the router kept every request path it received in memory. (@aaronmallen in #312)

### Security

- Apply path-scoped middleware to percent-encoded request paths. Previously, a path like `/%61dmin/...` reached mounted apps and globbed routes inside `scope "admin"` without running that scope's middleware, such as authentication. (@timriley, @thegraystack in GHSA-3rqp-v47r-m76g)
- Match mount prefixes on whole path segments only. Previously, a mount at `/admin` also matched `/adminfoo` and `/admin%2Ffoo`, which skipped middleware for the `/admin` path. Requests like `/admin.json` no longer reach an app mounted at `/admin`. (@timriley in GHSA-3rqp-v47r-m76g)
- Run the middleware of the scope a request's route belongs to, when scopes on separate branches both match the request. (@timriley in GHSA-3rqp-v47r-m76g)

  Previously, path-scoped middleware was chosen from the request path alone, preferring fixed path segments over variable ones, while the router chose the route separately. The two could disagree. For example, with `use` in both `scope "api"` and `scope ":locale"`, `/api/admin` matches both (with `locale = "api"`). The path chose the `api` middleware, but the router sent the request to the `:locale` scope's `/admin` route, which then ran without the `:locale` middleware.

  This also affected mounts and globbed routes in sibling scopes, sibling variable scopes such as `/books/:id` and `/books/:book_id`, optional scopes such as `scope "(:locale)"`, and requests where a fixed scope's path was a dead end.

  Now, when a request matches scopes on separate branches, the router finds the route first, and the request runs the middleware of the scope the route was defined in. Below the end of the route's own path (for mounts and globbed routes), the rest of the request path chooses any deeper scope, as before. Requests that match only nested scopes, such as `/admin` and `/admin/reports`, work exactly as before, as do apps with no scopes on separate branches.

  If the root (`"/"`) middleware stack includes `Rack::MethodOverride` (as Hanami's does), it is applied before the scope is chosen, so a method override form reaches its route and runs that route's scope's middleware. `Rack::MethodOverride` in any other stack runs only after the scope is chosen. For these requests, middleware placed before `Rack::MethodOverride` in the root stack sees the overridden method. Errors raised while reading the form body, such as Rack's multipart limit errors, don't pass through that middleware (for example, error rendering).

  Middleware that changes the request's path or method after the scope is chosen is trusted, as before: the router routes the changed request, even to a route in a scope whose middleware did not run. Rewrites meant to affect routing belong outside the app, for example in `config.ru`.

  One case now runs different middleware than before. When a fixed scope and a variable scope both match a request, and the router calls a route from the variable scope, that route now runs its own scope's middleware, not the fixed scope's. For example:

  ```ruby
  scope "stations" do
    scope ":id" do
      use StationMiddleware
      get "/edit", to: "stations.edit"
    end

    scope "new" do
      use NewStationGuard
      get "/", to: "stations.new"
    end
  end
  ```

  `GET /stations/new/edit` is routed to `stations.edit` (with `id = "new"`), so it now runs `StationMiddleware`, not `NewStationGuard`. Before, it ran `NewStationGuard` only because the path starts with `/stations/new`. The same applies to `scope ":locale"` next to `scope "admin"`: `GET /admin/about`, routed to the `/:locale/about` route, now runs the `:locale` middleware, not the `admin` middleware. It also applies to two variable scopes, such as `scope ":locale"` and `scope ":org"`, where the path alone chose whichever came first. To keep the old coverage, `use` the middleware in both scopes, or in a shared parent scope.

[3.0.2]: https://github.com/hanami/hanami-router/compare/v3.0.1...v3.0.2

## [3.0.1] - 2026-11-24

### Security

- Apply a scope's middleware to all of its paths when it contains a nested scope or slice with its own middleware. Previously, paths in the outer scope that weren't in the nested scope skipped the outer scope's middleware, such as authentication. (@parndt in GHSA-73j7-6jvw-2v7g)
- Stop concurrent requests to the same route from receiving each other's path params. Matching a route stored the captured params on the route itself, so a thread switch between matching and reading them could give one request another's params. (@parndt in GHSA-wgjv-fq27-94m7)

[3.0.1]: https://github.com/hanami/hanami-router/compare/v3.0.0...v3.0.1

## [3.0.0] - 2026-06-30

### Added

- Add `#redirect_permanent` and `#redirect_temporary` helpers for 301 and 302 responses. (@cllns in #302)

### Changed

- **BREAKING:** `#redirect` now requires an explicit `code:` argument. Use `#redirect_permanent` or `#redirect_temporary` for the common cases, and pass `code:` to `#redirect` for less common codes (e.g. `303`, `307`, `308`). (@cllns in #302)
- Upgrade mustermann to 3.1 and remove mustermann-contrib dependency. (@rkh in #300)
- Require Ruby 3.3 or newer.

### Fixed

- Only parse the request body into params when the content type is `application/x-www-form-urlencoded`. Previously, with no body parser middleware in use, posting a multipart upload (or other non-form body) could raise `Rack::QueryParser::InvalidParameterError`. (@cllns and @timriley in #305)
- Allow URL generation (via `#path`) to work with array variables. (@inouire in #304)

[3.0.0]: https://github.com/hanami/hanami-router/compare/v2.3.1...v3.0.0

## [3.0.0.rc1] - 2026-06-16

### Added

- Add `#redirect_permanent` and `#redirect_temporary` helpers for 301 and 302 responses. (@cllns in #302)

### Changed

- **BREAKING:** `#redirect` now requires an explicit `code:` argument. Use `#redirect_permanent` or `#redirect_temporary` for the common cases, and pass `code:` to `#redirect` for less common codes (e.g. `303`, `307`, `308`). (@cllns in #302)
- Upgrade mustermann to 3.1 and remove mustermann-contrib dependency. (@rkh in #300)
- Require Ruby 3.3 or newer.

### Fixed

- Allow URL generation (via `#path`) to work with array variables. (@inouire in #304)

[3.0.0.rc1]: https://github.com/hanami/hanami-router/compare/v2.3.1...v3.0.0.rc1

## [2.3.3] - 2026-12-09

### Security

- Apply path-scoped middleware to percent-encoded request paths. Previously, a path like `/%61dmin/...` reached mounted apps and globbed routes inside `scope "admin"` without running that scope's middleware, such as authentication. (@timriley, @thegraystack in GHSA-3rqp-v47r-m76g)
- Match mount prefixes on whole path segments only. Previously, a mount at `/admin` also matched `/adminfoo` and `/admin%2Ffoo`, which skipped middleware for the `/admin` path. Requests like `/admin.json` no longer reach an app mounted at `/admin`. (@timriley in GHSA-3rqp-v47r-m76g)
- Run the middleware of the scope a request's route belongs to, when scopes on separate branches both match the request. (@timriley in GHSA-3rqp-v47r-m76g)

  Previously, path-scoped middleware was chosen from the request path alone, preferring fixed path segments over variable ones, while the router chose the route separately. The two could disagree. For example, with `use` in both `scope "api"` and `scope ":locale"`, `/api/admin` matches both (with `locale = "api"`). The path chose the `api` middleware, but the router sent the request to the `:locale` scope's `/admin` route, which then ran without the `:locale` middleware.

  This also affected mounts and globbed routes in sibling scopes, sibling variable scopes such as `/books/:id` and `/books/:book_id`, optional scopes such as `scope "(:locale)"`, and requests where a fixed scope's path was a dead end.

  Now, when a request matches scopes on separate branches, the router finds the route first, and the request runs the middleware of the scope the route was defined in. Below the end of the route's own path (for mounts and globbed routes), the rest of the request path chooses any deeper scope, as before. Requests that match only nested scopes, such as `/admin` and `/admin/reports`, work exactly as before, as do apps with no scopes on separate branches.

  If the root (`"/"`) middleware stack includes `Rack::MethodOverride` (as Hanami's does), it is applied before the scope is chosen, so a method override form reaches its route and runs that route's scope's middleware. `Rack::MethodOverride` in any other stack runs only after the scope is chosen. For these requests, middleware placed before `Rack::MethodOverride` in the root stack sees the overridden method. Errors raised while reading the form body, such as Rack's multipart limit errors, don't pass through that middleware (for example, error rendering).

  Middleware that changes the request's path or method after the scope is chosen is trusted, as before: the router routes the changed request, even to a route in a scope whose middleware did not run. Rewrites meant to affect routing belong outside the app, for example in `config.ru`.

  One case now runs different middleware than before. When a fixed scope and a variable scope both match a request, and the router calls a route from the variable scope, that route now runs its own scope's middleware, not the fixed scope's. For example:

  ```ruby
  scope "stations" do
    scope ":id" do
      use StationMiddleware
      get "/edit", to: "stations.edit"
    end

    scope "new" do
      use NewStationGuard
      get "/", to: "stations.new"
    end
  end
  ```

  `GET /stations/new/edit` is routed to `stations.edit` (with `id = "new"`), so it now runs `StationMiddleware`, not `NewStationGuard`. Before, it ran `NewStationGuard` only because the path starts with `/stations/new`. The same applies to `scope ":locale"` next to `scope "admin"`: `GET /admin/about`, routed to the `/:locale/about` route, now runs the `:locale` middleware, not the `admin` middleware. It also applies to two variable scopes, such as `scope ":locale"` and `scope ":org"`, where the path alone chose whichever came first. To keep the old coverage, `use` the middleware in both scopes, or in a shared parent scope.

[2.3.3]: https://github.com/hanami/hanami-router/compare/v2.3.2...v2.3.3

## [2.3.2] - 2026-12-02

### Fixed

- Fix a memory leak where the router kept every request path it received in memory. (@aaronmallen in #312)

### Security

- Apply a scope's middleware to all of its paths when it contains a nested scope or slice with its own middleware. Previously, paths in the outer scope that weren't in the nested scope skipped the outer scope's middleware, such as authentication. (@parndt in GHSA-73j7-6jvw-2v7g)
- Stop concurrent requests to the same route from receiving each other's path params. Matching a route stored the captured params on the route itself, so a thread switch between matching and reading them could give one request another's params. (@parndt in GHSA-wgjv-fq27-94m7)

[2.3.2]: https://github.com/hanami/hanami-router/compare/v2.3.1...v2.3.2

## [2.3.1] - 2025-12-17

### Changed

- Require Rack version 2.2.16 or higher, which is the earliest version of Rack 2.x that will run on Ruby 4.0 as well as our currently supported Ruby versions (3.2, 3.3, 3.4). (@cllns in 2b15582)

### Fixed

- Set correct Rack `"SCRIPT_NAME"` value for mounts under dynamic prefixes. (@timriley in #294).

    For example, given a mount under `scope '/stations/:station_id'`, the "SCRIPT_NAME" will be e.g. `"/stations/42"` rather than `"/stations/:station_id"`.
- For a mount with a prefix, allow the Rack `"PATH_INFO"` value to remain an empty string when a request is made for that exact prefix only. (@timriley in #295)

    Given the following:
    
    ```ruby
    mount ->(env) { [200, {}, [env["PATH_INFO"]] }, at: "/settings"
    ```
    
    When a request is made to `"/settings"`, the `"SCRIPT_NAME"` will be `"/settings"` and `"PATH_INFO"` will be `""`. This ensures that the Rack environment can be used to reconstruct the same path as used for the original request.
    
    To ensure a mounted router instance can still route to its root, treat `""` the same as `"/"` for the purposes of matching routes.

[2.3.1]: https://github.com/hanami/hanami-router/compare/v2.3.0...v2.3.1

## v2.3.0 - 2025-11-12

### Changed

- Allow scopes to be given a custom name prefix, with `as:`. This prefix is given to any named routes within the scope. (@timriley in #286)
- Allow route names given to `as:` to specify their own _prefix_, which goes before any name prefixes added by the scopes the route is nested within. To specify a prefix, provide an array to `as:`. (@timriley in #286)

  ```ruby
  scope "backend" do
    scope "admin", as: :secret do
      get "/cats/new", to: ->(*) { [200, {}, ["OK"]] }, as: [:new, :cat]
    end
  end

  router.path(:new_backend_secret_cat)
  # => "/backend/admin/cats/new
  ```
- As part of Rack v2/v3 compatibility, improve coordination between `Hanami::Middleware::BodyParser` and `Hanami::Router` regarding access of the request body. (@timriley in #287)

  `BodyParser` will now make `env["rack.input"]` rewindable, and rewind the body after accessing it, ensuring downstream users can still read `"rack.input"` if needed. `Router` will only attempt to make `"rack.input"` rewindable if it hasn’t already been made so.
- Change `Hanami::Middleware::BodyParser::Parser` to refer to `media_types` instead of `mime_types`. (@timriley in #289)

  A body parser subclass should now look like this:

  ```ruby
  class CustomParser < Hanami::Middleware::BodyParser::Parser
    def self.media_types = ["application/custom"]
    def parse(body)
      body # Your parsing logic here
    end
  end
  ```
- Allow `Hanami::Middleware::BodyParser` to be initialized with a single body parser, instead of requiring an array. (@timriley in #288)

  ```ruby
  Hanami::Middleware::BodyParser.new(app, MyCustomParser)
  ```

## v2.3.0.beta2 - 2025-10-17

### Changed

- [Kyle Plump] Improve runtime performance by building mustermann matchers when routes are first built. This corrects a performance regression introduced with the fixes in v2.2.0. (#279)
- Drop support for Ruby 3.1

## v2.3.0.beta1 - 2025-10-03

### Changed

- [Kyle Plump, Tim Riley] Support Rack 3 in addition to Rack 2 (#277)
- [Sven Schwyn] Convert -, +, ~, and . to underscore in URL helper names (#280)
- [inouire] Allow redirects to absolute URLs: `redirect "/redirect", to: "https://hanamirb.org/"` (#282)

## v2.2.0 - 2024-11-05

### Changed

- [Damian C. Rossney, Kyle Plump] Scopes with a dynamic segment (e.g. `scope ":locale" do`) and containing a `root` route will no longer match the root route for requests with a trailing slash. This makes the behavior consistent with scopes using static strings. (#273)

### Fixed

- [Damian C. Rossney, Kyle Plump] Support paths with different variable names in same path location (#273)

## v2.2.0.rc1 - 2024-10-29

## v2.2.0.beta2 - 2024-09-25

## v2.2.0.beta1 - 2024-07-16

### Changed

- Drop support for Ruby 3.0

## v2.1.0 - 2024-02-27

### Fixed

- [Pat Allan] Fix PATH_INFO and SCRIPT_NAME for Rack apps mounted at the root (keep the leading slash in PATH_INFO, and set SCRIPT_NAME to a blank string)
- [Pat Allan] Process glob routes and mounted apps together, so that the routes can be handled in the user-specified order (previously, a root-mounted app would handle routes even if matching globs were declared earlier)

### Changed

- [Pat Allan] Pass keyword args through to middleware

## v2.1.0.rc3 - 2024-02-16

## v2.1.0.rc2 - 2023-11-08

## v2.1.0.rc1 - 2023-11-02

## v2.1.0.beta1 - 2023-06-29

### Added

- [Tim Riley] Accept `not_allowed_proc:` argument when initializing `Hanami::Router`. This allows
  customisation of the `not_allowed` behavior like for `not_found` (#259)

## v2.0.2 - 2022-12-25

### Added

- [Luca Guidi] Official support for Ruby 3.2

## v2.0.1 - 2022-12-06

### Added

- [Armin, Luca Guidi] Introduce `Hanami::Middleware::BodyParser::FormParser` to parse multipart file upload

### Fixed

- [Luca Guidi] Return HTTP response header `Allow` when returning `405` HTTP status

## v2.0.0 - 2022-11-22

### Fixed

- [Luca Guidi] Don't parse request body when Body Parser already parsed it

## v2.0.0.rc1 - 2022-11-08

### Fixed

- [Luca Guidi] During routes inspection, ensure to print path prefixes for nested named routes

### Changed

- [Benjamin Klotz] `Hanami::Middleware::BodyParser::Parser#parse` (abstract method) to raise `NoMethodError` instead of `NotImplementedError`

## v2.0.0.beta4 - 2022-10-24

### Changed

- [Peter Solnica] `Hanami::Middleware::BodyParser` can be initialized with one or more formats and additional custom mime types per format (`Hanami::Middleware::BodyParser.new(app, [:json, :xml])` or `Hanami::Middleware::BodyParser.new(app, [json: "application/json+scim"])`) (#230)

## v2.0.0.beta2 - 2022-08-16

### Fixed

- [Luca Guidi] [Internal] Ensure `Hanami::Middleware::Error` class is available where it is needed [#225]

## v2.0.0.beta1 - 2022-07-20

### Added

- [Marc Busqué] Introduced `Hanami::Router::Formatter::CSV` for CSV inspection of the routes

### Fixed

- [Marc Busqué] Routes inspection: Don't print empty line after the definition of a `get` route
- [Marc Busqué] Routes inspection: Print `<controller>.<action>` instead of `(proc)`
- [Marc Busqué] Routes inspection: Print `(block)` instead of `NilClass` when inspecting a route block

## v2.0.0.alpha6 - 2022-02-10

### Added

- [Luca Guidi] Official support for MRI 3.1
- [Luca Guidi] Parse non-GET request body and make it available in Rack env under the `router.params` key. For JSON requests, please use `Hanami:::Middleware::JsonParser`

### Changed

- [Luca Guidi] Drop support for Ruby: MRI 2.6, and 2.7.

## v2.0.0.alpha5 - 2021-05-04

### Added

- [Luca Guidi] Introduced `Hanami::Router#to_inspect` which returns a string blob with all the routes formatted for human readability

## v2.0.0.alpha4 - 2021-01-16

### Added

- [Luca Guidi] Official support for MRI 3.0
- [Luca Guidi] Introduced `Hanami::Middleware::BodyParser::Parser` as superclass for body parsers
- [Paweł Świątkowski] Added `not_found:` option to `Hanami::Router#initialize` to customize HTTP 404 status

## v2.0.0.alpha3 - 2020-05-20

### Fixed

- [Luca Guidi] `Hanami::Router#initialize` do not yield block if not given
- [Luca Guidi] Ensure to not accidentally cache response headers for HTTP 404 and 405
- [Luca Guidi] Ensure scoped root to not be added as trailing slash

## v2.0.0.alpha2 - 2020-02-19

### Added

- [Luca Guidi] Block syntax. Routes definition accept a block which returning value is the body of the Rack response.
- [Luca Guidi] Added `resolver:` option to `Hanami::Router#initialize` to provide your own strategy to load endpoints.

### Changed

- [Luca Guidi] Removed `Hanami::Router#resource` and `#resources`.
- [Luca Guidi] Removed loading of routes endpoints.
- [Luca Guidi] Removed `inflector:` from `Hanami::Router#initialize`
- [Luca Guidi] Removed `scheme:`, `host:`, `port:` from `Hanami::Router#initialize`, use `base_url:` instead.

## v2.0.0.alpha1 - 2019-01-30

### Added

- [Luca Guidi] Introduce `Hanami::Router#scope` to support single routing tier for Hanami
- [Semyon Pupkov] Added `inflector:` option for `Hanami::Router#initialize` based on `dry-inflector`

### Changed

- [Luca Guidi] Drop support for Ruby: MRI 2.3, and 2.4.
- [Luca Guidi] Renamed `Hanami::Router#namespace` => `#prefix`
- [Gustavo Caso] Remove body cleanup for `HEAD` requests
- [Semyon Pupkov] Remove the ability to force SSL (`force_ssl:` option for `Hanami::Router#initialize`)
- [Gustavo Caso] Remove router body parsers (`parsers:` option for `Hanami::Router#initialize`)
- [Luca Guidi] Globbed path requires named capture (was `get "/files/*"`, now is `get "/files/*names"`)
- [Luca Guidi] Router is frozen after initialization
- [Luca Guidi] All the code base respects the frozen string pragma
- [Luca Guidi] `Hanami::Router#initialize` requires `configuration:` option if routes endpoints are `Hanami::Action` subclasses

## v1.3.2 - 2019-02-13

### Added

- [Luca Guidi] Official support for Ruby: MRI 2.7
- [Luca Guidi] Support `rack` 2.1

## v1.3.1 - 2019-01-18

### Added

- [Luca Guidi] Official support for Ruby: MRI 2.6
- [Luca Guidi] Support `bundler` 2.0+

## v1.3.0 - 2018-10-24

### Fixed

- [Tim Riley] Skip attempting to parse unknown types in `Hanami::Middleware::BodyParser`

## v1.3.0.beta1 - 2018-08-08

### Added

- [Luca Guidi] Official support for JRuby 9.2.0.0
- [Gustavo Caso] Introduce `Hanami::Middleware::BodyParser` Rack middleware to parse payload of non-GET HTTP requests.

### Deprecated

- [Alfonso Uceda] Deprecate `Hanami::Router.new(force_ssl: true)`. Use webserver (eg. Nginx), Rack middleware (eg. `rack-ssl`), or another strategy to force HTTPS connection.
- [Gustavo Caso] Deprecate `Hanami::Router.new(body_parsers: [:json])`. Use `Hanami::Middleware::BodyParser` instead.

## v1.2.0 - 2018-04-11

## v1.2.0.rc2 - 2018-04-06

## v1.2.0.rc1 - 2018-03-30

## v1.2.0.beta2 - 2018-03-23

## v1.2.0.beta1 - 2018-02-28

## v1.1.1 - 2018-02-27

### Added

- [Luca Guidi] Official support for Ruby: MRI 2.5

### Fixed

- [malin-as] Ensure `Hanami::Router` to properly respond to `unlink`

## v1.1.0 - 2017-10-25

## v1.1.0.rc1 - 2017-10-16

### Added

- [Sergey Fedorov] Allow Rack applications to be mounted inside a namespace. (`namespace "api" { mount V1::App, at: "/v1" }`)

## v1.1.0.beta3 - 2017-10-04

## v1.1.0.beta2 - 2017-10-03

## v1.1.0.beta1 - 2017-08-11

## v1.0.1 - 2017-07-10

### Added

- [Luca Guidi] Introduce new introspection methods (`#redirect?` and `#redirection_path`) for recognized routes (see `Hanami::Router#recognize`)

### Fixed

- [Luca Guidi] Ensure `Hanami::Router#redirect` to be compatible with `#recognize`

## v1.0.0 - 2017-04-06

## v1.0.0.rc1 - 2017-03-31

## v1.0.0.beta3 - 2017-03-17

## v1.0.0.beta2 - 2017-03-02

### Fixed

- [Valentyn Ostakh] Deep symbolize params from parsed body
- [Luca Guidi] `Hanami::Router#recognize` must return a non-routeable object when the endpoint cannot be resolved

## v1.0.0.beta1 - 2017-02-14

### Added

- [Luca Guidi] Official support for Ruby: MRI 2.4
- [Jakub Pavlík] Added `:as` option for RESTful resources (eg. `resources :psi, controller: 'dogs', as: 'dogs'`)

### Changed

- [Pascal Betz] Make compatible with Rack 2.0 only

## v0.8.1 - 2016-11-18

### Fixed

- [Luca Guidi] Ensure JSON body parser to not eval untrusted input

## v0.8.0 - 2016-11-15

### Added

- [Kyle Chong] Referenced params from body parses in Rack env via `router.parsed_body`

### Fixed

- [Luca Guidi & Lucas Hosseini] Ensure params from routes take precedence over params from body parsing
- [Luca Guidi] Ensure inspector to respect path prefix of mouted apps

### Changed

- [Luca Guidi] Official support for Ruby: MRI 2.3+ and JRuby 9.1.5.0+

## v0.7.0 - 2016-07-22

### Added

- [Sean Collins] Introduced `Hanami::Router#root`. Example: `root to: 'home#index'`, equivalent to `get '/', to: 'home#index', as: :root`.
- [Nicola Racco] Allow to mount Rack applications at a specific host. Example: `mount Blog, host: 'blog'`, which will be hit for `GET http://blog.example.com`
- [Luca Guidi] Support `multi_json` gem as backend for JSON body parser. If `multi_json` is present in the gem bundle, it will be used, otherwise it will fallback to Ruby's `JSON`.
- [Luca Guidi] Introduced `Hanami::Routing::RecognizedRoute#path` in order to allow a better introspection

### Fixed

- [Andrew De Ponte] Make routes inspection to work when non-Hanami apps are mounted
- [Andrew De Ponte] Ensure to set the right `SCRIPT_NAME` in Rack env for mounted Hanami apps
- [Luca Guidi] Fix `NoMethodError` when `Hanami::Router#recognize` is invoked with a Rack env or a route name or a path that can't be recognized

### Changed

– [Luca Guidi] Drop support for Ruby 2.0 and 2.1. Official support for JRuby 9.0.5.0+

## v0.6.2 - 2016-02-05

### Fixed

- [Anton Davydov] Fix double leading slash for Capybara's `current_path`

## v0.6.1 - 2016-01-27

### Fixed

- [Luca Guidi] Fix body parsers for non Hash requests

## v0.6.0 - 2016-01-22

### Changed

- [Luca Guidi] Renamed the project

## v0.5.1 - 2016-01-19

- [Anton Davydov] Print stacked lines for routes inspection

## v0.5.0 - 2016-01-12

### Added

- [Luca Guidi] Added `Lotus::Router#recognize` as a testing facility. Example `router.recognize('/') # => associated route`
- [Luca Guidi] Added `Lotus::Router.define` in order to wrap routes definitions in `config/routes.rb` when `Lotus::Router` is used outside of Lotus projects
- [David Strauß] Make `Lotus::Routing::Parsing::JsonParser` compatible with `application/vnd.api+json` MIME Type
- [Alfonso Uceda Pompa] Improved exception messages for `Lotus::Router#path` and `#url`

### Fixed

- [Alfonso Uceda Pompa] Ensure `Lotus::Router#path` and `#url` to generate correct URL for mounted applications
- [Vladislav Zarakovsky] Ensure Force SSL mode to respect Rack SPEC

### Changed

- [Alfonso Uceda Pompa] A failure for body parsers raises a `Lotus::Routing::Parsing::BodyParsingError` exception
- [Karim Tarek] Introduced `Lotus::Router::Error` and let all the framework exceptions to inherit from it.

## v0.4.3 - 2015-09-30

### Added

- [Luca Guidi] Official support for JRuby 9k+

## v0.4.2 - 2015-07-10

### Fixed

- [Alfonso Uceda Pompa] Ensure mounted applications to not repeat their prefix (eg `/admin/admin`)
- [Thiago Felippe] Ensure router inspector properly prints routes with repeated entries (eg `/admin/dashboard/admin`)

## v0.4.1 - 2015-06-23

### Added

- [Alfonso Uceda Pompa] Force SSL (eg `Lotus::Router.new(force_ssl: true`).
- [Alfonso Uceda Pompa] Allow router to accept a `:prefix` option, in order to generate prefixed routes.

## v0.4.0 - 2015-05-15

### Added

- [Alfonso Uceda Pompa] Nested RESTful resource(s)

### Changed

- [Alfonso Uceda Pompa] RESTful resource(s) have a correct pluralization/singularization for variables and named routes (eg. `/books/:id` is now `:book` instead of `:books`)

## v0.3.0 - 2015-03-23

## v0.2.1 - 2015-01-30

### Added

- [Alfonso Uceda Pompa] Lotus::Action compat: invoke `.call` if defined, otherwise fall back to `#call`.

## v0.2.0 - 2014-12-23

### Added

- [Luca Guidi & Alfonso Uceda Pompa] Introduced routes inspector for CLI
- [Luca Guidi & Janko Marohnić] Introduced body parser for JSON
- [Luca Guidi] Introduced request body parsers: they parse body and turn into params.
- [Fred Wu] Introduced Router#define

### Fixed

- [Luca Guidi] Fix for member/collection actions in RESTful resource(s): allow to take actions with a leading slash.
- [Janko Marohnić] Fix for nested namespaces and RESTful resource(s) under namespace. They were generating wrong route names.
- [Luca Guidi] Made InvalidRouteException to inherit from StandardError so it can be catched from anonymous `rescue` clause
- [Luca Guidi] Fix RESTful resource(s) to respect :only/:except options

### Changed

- [Luca Guidi] Aligned naming conventions with Lotus::Controller: no more BooksController::Index. Use Books::Index instead.
- [Luca Guidi] Removed `:prefix` option for routes. Use `#namespace` blocks instead.
- [Janko Marohnić] Make 301 the default redirect status

## v0.1.1 - 2014-06-23

### Added

- [Luca Guidi] Introduced Lotus::Router#mount
- [Luca Guidi] Let specify a pattern for Lotus::Routing::EndpointResolver
- [Luca Guidi] Make Lotus::Routing::Endpoint::EndpointNotFound to inherit from StandardError, instead of Exception. This make it compatible with Rack::ShowExceptions.

## v0.1.0 - 2014-01-23

### Added

- [Luca Guidi] Official support for Ruby 2.1
- [Luca Guidi] Added support for OPTIONS HTTP verb
- [Luca Guidi] Added Lotus::Routing::EndpointNotFound when a lazy endpoint can't be found
- [Luca Guidi] Make action separator customizable via Lotus::Router options.
- [Luca Guidi] Catch http_router exceptions and re-raise them with names under Lotus::Routing. This helps to have a stable public API.
- [Luca Guidi] Lotus::Routing::Resource::CollectionAction use configurable controller and action name separator over the hardcoded value
- [Luca Guidi] Implemented Lotus::Routing::Namespace#resource
- [Luca Guidi] Lotus::Routing::EndpointResolver now accepts options to inject namespace and suffix
- [Luca Guidi] Allow resolver and route class to be injected via options
- [Luca Guidi] Return 404 for not found and 405 for unacceptable HTTP method
- [Luca Guidi] Allow non-finished Rack responses to be used
- [Luca Guidi] Implemented lazy loading for endpoints
- [Luca Guidi] Implemented Lotus::Router.new to take a block and define routes
- [Luca Guidi] Add support for resource
- [Luca Guidi] Support for resource's member and collection
- [Luca Guidi] Add support for namespaces
- [Luca Guidi] Added support for RESTful resources
- [Luca Guidi] Add support for POST, DELETE, PUT, PATCH, TRACE
- [Luca Guidi] Routes constraints
- [Luca Guidi] Named urls
- [Luca Guidi] Added support for Procs as endpoints
- [Luca Guidi] Implemented redirect
- [Luca Guidi] Basic routing
