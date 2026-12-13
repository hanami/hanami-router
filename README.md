<!--- This file is synced from hanakai-rb/repo-sync -->

[actions]: https://github.com/hanami/hanami-router/actions
[chat]: https://discord.gg/naQApPAsZB
[forum]: https://discourse.hanakai.org
[rubygem]: https://rubygems.org/gems/hanami-router

# Hanami Router [![Gem Version](https://badge.fury.io/rb/hanami-router.svg)][rubygem] [![CI Status](https://github.com/hanami/hanami-router/workflows/CI/badge.svg)][actions]

[![Forum](https://img.shields.io/badge/Forum-dc360f?logo=discourse&logoColor=white)][forum]
[![Chat](https://img.shields.io/badge/Chat-717cf8?logo=discord&logoColor=white)][chat]

## Installation

Add this line to your application's Gemfile:

```ruby
gem "hanami-router"
```

And then execute:

```shell
$ bundle
```

Or install it yourself as:

```shell
$ gem install hanami-router
```

## Getting Started

Create a file named `config.ru`

```ruby
# frozen_string_literal: true
require "hanami/router"

app = Hanami::Router.new do
  get "/", to: ->(env) { [200, {}, ["Welcome to Hanami!"]] }
end

run app
```

From the shell:

```shell
$ bundle exec rackup
```

## Usage

__Hanami::Router__ is designed to work as a standalone framework or within a
context of a [Hanami](http://hanamirb.org) application.

For the standalone usage, it supports neat features:

### A Beautiful DSL:

```ruby
Hanami::Router.new do
  root                to: ->(env) { [200, {}, ["Hello"]] }
  get "/lambda",      to: ->(env) { [200, {}, ["World"]] }
  get "/dashboard",   to: Dashboard::Index
  get "/rack-app",    to: RackApp.new

  permanent_redirect "/legacy", to: "/"

  mount Api::App, at: "/api"

  scope "admin" do
    get "/users", to: Users::Index
  end
end
```

### Fixed string matching:

```ruby
Hanami::Router.new do
  get "/hanami", to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
end
```

### String matching with variables:

```ruby
Hanami::Router.new do
  get "/flowers/:id", to: ->(env) { [200, {}, ["Hello from Flower no. #{ env["router.params"][:id] }!"]] }
end
```

### Variables Constraints:

```ruby
Hanami::Router.new do
  get "/flowers/:id", id: /\d+/, to: ->(env) { [200, {}, [":id must be a number!"]] }
end
```

### String matching with globbing:

```ruby
Hanami::Router.new do
  get "/*match", to: ->(env) { [200, {}, ["This is catch all: #{ env["router.params"].inspect }!"]] }
end
```

### String matching with optional tokens:

```ruby
Hanami::Router.new do
  get "/hanami(.:format)" to: ->(env) { [200, {}, ["You"ve requested #{ env["router.params"][:format] }!"]] }
end
```

### Support for the most common HTTP methods:

```ruby
endpoint = ->(env) { [200, {}, ["Hello from Hanami!"]] }

Hanami::Router.new do
  get     "/hanami", to: endpoint
  post    "/hanami", to: endpoint
  put     "/hanami", to: endpoint
  patch   "/hanami", to: endpoint
  delete  "/hanami", to: endpoint
  trace   "/hanami", to: endpoint
  options "/hanami", to: endpoint
end
```

### Root:

```ruby
Hanami::Router.new do
  root to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
end
```

### Redirect:

```ruby
Hanami::Router.new do
  get "/redirect_destination", to: ->(env) { [200, {}, ["Redirect destination!"]] }
  permanent_redirect "/legacy",     to: "/redirect_destination"
  temporary_redirect "/today",      to: "/redirect_destination"
  permanent_redirect "/learn-more", to: "https://hanamirb.org/"
  permanent_redirect "/chat",       to: URI("xmpp://myapp.net/")

  # For less common codes (303, 307, 308), use redirect with an explicit code:
  redirect "/submit", to: "/result", code: 303
end
```

### Named routes:

```ruby
router = Hanami::Router.new(scheme: "https", host: "hanamirb.org") do
  get "/hanami", to: ->(env) { [200, {}, ["Hello from Hanami!"]] }, as: :hanami
end

router.path(:hanami) # => "/hanami"
router.url(:hanami)  # => "https://hanamirb.org/hanami"
```


### Scopes:

```ruby
router = Hanami::Router.new do
  scope "animals" do
    scope "mammals" do
      get "/cats", to: ->(env) { [200, {}, ["Meow!"]] }, as: :cats
    end
  end
end

# and it generates:

router.path(:animals_mammals_cats) # => "/animals/mammals/cats"
```



### Mount Rack applications:

Mounting a Rack application will forward all kind of HTTP requests to the app,
when the request path matches the `at:` path.

```ruby
Hanami::Router.new do
  mount MyRackApp.new, at: "/foo"
end
```

### Middleware:

Call `use` to add Rack middleware to the router. Outside any scope, the middleware runs for every request, before the router chooses a route. Inside a scope, it runs only for the routes in that scope, after the router chooses the route.

```ruby
Hanami::Router.new do
  use Rack::MethodOverride

  scope "admin" do
    use AdminAuthentication
    get "/", to: AdminDashboard.new
  end
end
```

### Duck typed endpoints:

Everything that responds to `#call` is invoked as it is:

```ruby
Hanami::Router.new do
  get "/hanami",     to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
  get "/rack-app",   to: RackApp.new
  get "/method",     to: ActionControllerSubclass.action(:new)
end
```

### Implicit Not Found (404):

```ruby
router = Hanami::Router.new
router.call(Rack::MockRequest.env_for("/unknown")).status # => 404
```

### Explicit Not Found:

```ruby
router = Hanami::Router.new(not_found: ->(_) { [499, {}, []]})
router.call(Rack::MockRequest.env_for("/unknown")).status # => 499
```

### Params

The router gives your endpoints the params from the request path, the query string and the request body, with symbol keys.

Block endpoints and `Hanami::Router::Params` parse form bodies for you. This includes `application/x-www-form-urlencoded` bodies and `multipart/form-data` bodies with file uploads. You need a [body parser](#body-parsers) only for other types of body, such as JSON.

#### Params in block endpoints

Inside a block endpoint, `params` returns all the params for the request. If two sources have a param with the same name, this order applies:

1. Path params override body params and query string params.
2. Body params override query string params.

You can also read each source on its own: `path_params`, `query_params` and `body_params`. The query string and body are parsed only when you first ask for them.

The hashes these methods return belong to the current request, and you can change them. `path_params` returns the same hash as `env["router.path_params"]`, so changes to it show up there too.

```ruby
Hanami::Router.new do
  patch "/books/:id" do
    # PATCH /books/1?page=2, with the form body title=Dune
    path_params  # => {id: "1"}
    query_params # => {page: "2"}
    body_params  # => {title: "Dune"}
    params       # => {title: "Dune", page: "2", id: "1"}
  end
end
```

`body_params` includes the fields and files from a multipart form. So a file upload works without a body parser:

```ruby
Hanami::Router.new do
  post "/uploads" do
    file = params[:file] # => {filename: "photo.jpg", type: "image/jpeg", tempfile: #<Tempfile>, ...}
    "Uploaded #{file[:filename]}"
  end
end
```

#### Params in other endpoints

In any other endpoint, use `Hanami::Router::Params` to get the same params. It uses the same order as block endpoints.

```ruby
Hanami::Router.new do
  patch "/books/:id", to: ->(env) {
    params = Hanami::Router::Params.new(env)

    params.path  # => {id: "1"}
    params.query # => {page: "2"}
    params.body  # => {title: "Dune"}
    params.to_h  # => {title: "Dune", page: "2", id: "1"}

    [200, {}, ["Book #{params[:id]}"]]
  }
end
```

#### Params that can't be parsed

Sometimes the query string or the form body can't be parsed (for example, `?q=%zz`). The router still calls the endpoint, and the endpoint decides what to do.

A block endpoint responds with 400 Bad Request when it reads `params`, `query_params` or `body_params`. `path_params` still works.

`Hanami::Router::Params` raises `Hanami::Router::ParamsParsingError`. Rescue this error to send your own response:

```ruby
Hanami::Router.new do
  get "/search", to: ->(env) do
    params = Hanami::Router::Params.new(env)
    [200, {}, ["Results for #{params[:q]}"]]
  rescue Hanami::Router::ParamsParsingError
    [400, {}, ["Bad Request"]]
  end
end
```

#### Params in the Rack env

The router also puts params in the Rack env:

- `env["router.path_params"]` holds only the path params. Use it to tell a path param from a query string or body param with the same name.
- `env["router.params"]` holds the path params, the query string params, the params from a form-urlencoded body, and the params from a [body parser](#body-parsers), all in one hash.

`env["router.params"]` uses the same order as the params above. But it is different in these ways:

- It does not include the fields or files from a multipart body.
- If the router can't parse the query string or the form body, it leaves all of it out of this hash. It does not raise an error.

For these reasons, we recommend `Hanami::Router::Params` for endpoints that are not blocks.

### Body Parsers

Block endpoints and `Hanami::Router::Params` parse form bodies for you (see [Params](#params)). For other types of body, such as JSON, add `Hanami::Middleware::BodyParser`. It has a built-in JSON parser, and you can give it your own parsers.

#### JSON Parsing

```ruby
# frozen_string_literal: true

require "hanami/router"
require "hanami/middleware/body_parser"

app = Hanami::Router.new do
  use Hanami::Middleware::BodyParser, :json

  patch "/books/:id" do
    params.inspect
  end
end

run app
```

```shell
curl http://localhost:9292/books/1    \
  -H "Content-Type: application/json" \
  -d '{"published":"true"}'           \
  -X PATCH

# => {published: "true", id: "1"}
```

The JSON parser reads bodies with the type `application/json` or `application/vnd.api+json`. You get the parsed body from `body_params` and `params` in block endpoints, from `Hanami::Router::Params#body`, and in `env["router.params"]`. If the JSON is not an object (for example, an array), you get it under the `:_` key.

You can also add the body parser:

- Inside a `scope`, so that it runs only for the routes in that scope.
- In `config.ru`, in front of the router (`use Hanami::Middleware::BodyParser, :json` before `run app`).

If the body parser can't parse the JSON, it raises `Hanami::Middleware::BodyParser::BodyParsingError`. This occurs before the router calls the endpoint, so a block endpoint does not respond with 400 for it. To send your own response, rescue the error in a middleware that you add before the body parser.

#### Form Parsing

You don't need a body parser for form bodies. There is a built-in `:form` parser for multipart bodies. Use it only if your endpoints read multipart fields from `env["router.params"]`. You can use `Hanami::Router::Params` instead.

If you use the `:form` parser and it can't parse a multipart body, it raises `BodyParsingError`. Without the `:form` parser, block endpoints respond with 400 Bad Request for that body.

#### Custom Parsers

A parser gives its media types from `.media_types`. Its `#parse` method gets the body and the Rack env, and returns a Hash.

```ruby
# frozen_string_literal: true

require "hanami/router"
require "hanami/middleware/body_parser"

# See Hanami::Middleware::BodyParser::Parser
class XmlParser < Hanami::Middleware::BodyParser::Parser
  def self.media_types
    ["application/xml", "text/xml"]
  end

  # Parse the body and return a Hash
  def parse(body, env)
    # parse xml
  rescue SomeXmlParsingError => exception
    raise Hanami::Middleware::BodyParser::BodyParsingError, exception.message
  end
end

app = Hanami::Router.new do
  use Hanami::Middleware::BodyParser, XmlParser

  patch "/authors/:id" do
    params.inspect
  end
end

run app
```

```shell
curl http://localhost:9292/authors/1 \
  -H "Content-Type: application/xml" \
  -d '<name>LG</name>'               \
  -X PATCH

# => {name: "LG", id: "1"}
```

## Testing

```ruby
# frozen_string_literal: true

require "hanami/router"

router = Hanami::Router.new do
  get "/books/:id", to: "books.show", as: :book
end

route = router.recognize("/books/23?page=2")
route.verb        # => "GET"
route.endpoint    # => "books.show"
route.params      # => {page: "2", id: "23"}
route.path_params # => {id: "23"}
route.routable?   # => true

route = router.recognize(:book, id: 23)
route.verb        # => "GET"
route.endpoint    # => "books.show"
route.params      # => {id: "23"}
route.routable?   # => true

route = router.recognize("/books/23", {}, method: :post)
route.verb        # => "POST"
route.routable?   # => false
```

## Contributing

1. Fork this repo to your account and clone it locally (`git clone git@github.com:your-pseudo/your-cloned-repo.git`)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Install the dependencies (`bundle install`)
4. Run tests, they should all pass (`rake spec`)
5. Make your changes & check that the tests still pass. Add some test cases if needed.
6. Commit your changes (`git commit -am 'Add some feature'`)
7. Push to the branch (`git push origin my-new-feature`)
8. Create new Pull Request on Github with some context on what you're trying to fix or to improve with this contribution

Thank you for contributing!

## Links

- [User documentation](https://hanamirb.org)
- [API documentation](http://rubydoc.info/gems/hanami-router)


## License

See `LICENSE` file.

